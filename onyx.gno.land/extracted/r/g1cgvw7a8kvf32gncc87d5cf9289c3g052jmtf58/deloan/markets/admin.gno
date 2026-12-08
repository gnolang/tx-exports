package markets

import (
	"errors"
	"strconv"

	"chain"

	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/feerate"
	"gno.land/p/g1cgvw7a8kvf32gncc87d5cf9289c3g052jmtf58/deloan/market"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/nt/grc20reg/v0"
)

// Two roles, deliberately unequal:
//
//   - The GUARDIAN acts instantly but can only make markets safer: freeze,
//     pause, and cancel queued changes. It cannot lift a freeze or pause and
//     cannot veto its own replacement or an ownership transfer, and the owner
//     can revoke it instantly, so a stolen guardian key can halt markets only
//     until the owner notices (internal review).
//   - The OWNER changes risk: new markets, parameters, oracle tolerances, fee
//     recipient, roles. Every owner action is queued publicly and executes no
//     sooner than Delay later, so users can see a change coming and leave.
//
// Neither role can withdraw user funds; no code path lets it.

const (
	MinDelay    int64 = 600 // TESTNET BUILD ONLY (mainnet: 24 h / 48 h)
	MaxDelay    int64 = 30 * 24 * 3600
	LaunchDelay int64 = 600 // TESTNET BUILD ONLY (mainnet: 24 h / 48 h)
	GracePeriod int64 = 14 * 24 * 3600 // a ready action expires after this
)

// Hard limits on risk parameters. They bind the owner, and so any governance
// that becomes the owner: no vote can set a market outside them.
const (
	MaxLLTV             uint64 = 800_000_000_000_000_000 // 80%
	MinLiquidationBonus uint64 = 20_000_000_000_000_000  // 2%: liquidating must pay
	MaxBonus            uint64 = 150_000_000_000_000_000 // 15%: the penalty a borrower can face
	// MaxLLTVDrop limits how far one change may lower a market's LLTV, so a
	// vote can never push a crowd of healthy borrowers into liquidation at
	// once; a larger cut takes several changes, each behind the timelock.
	MaxLLTVDrop uint64 = 50_000_000_000_000_000 // 5 percentage points
	// LiquidationGrace is the longest liquidations wait after a market is
	// unpaused (the wait is as long as the pause lasted, up to this), so
	// borrowers can repay or add collateral first. Withdrawals of supplied
	// tokens wait with them, so the two sides reopen together (fourth pass D1).
	LiquidationGrace int64 = 3600
)

var (
	errNotOwner         = errors.New("markets: caller is not the owner")
	errNotGuardian      = errors.New("markets: caller is not the guardian or owner")
	errNotPending       = errors.New("markets: caller is not the pending owner")
	errBadAddress       = errors.New("markets: invalid address")
	errNoAction         = errors.New("markets: no such queued action")
	errNotReady         = errors.New("markets: action is still inside its timelock")
	errExpired          = errors.New("markets: action expired; queue it again")
	errDelay            = errors.New("markets: delay outside [MinDelay, MaxDelay]")
	errNoVeto           = errors.New("markets: the guardian cannot cancel a guardian or owner change")
	errBounds           = errors.New("markets: parameters outside the hard limits (LLTV <= 80%, bonus 2% to 15%)")
	errLLTVDrop         = errors.New("markets: LLTV may drop at most 5 points per change")
	errLiquidationGrace = errors.New("markets: liquidations wait after an unpause as long as the pause lasted, at most one hour")
	errWithdrawGrace    = errors.New("markets: after an unpause, withdrawals wait with liquidations as long as the pause lasted, at most one hour")
	errNotPaused        = errors.New("markets: market is not paused")
	errLeaveFirst       = errors.New("markets: users must have one full delay with withdrawals open before this change applies; the market is paused or its withdrawals reopened too recently")
	errImplChanged      = errors.New("markets: the GnoSwap pool implementation changed after this action was queued; queue it again")
)

var (
	owner        address = initialAdmin
	guardian     address = initialAdmin
	pendingOwner address
	delay        int64 = LaunchDelay

	queue               = avl.NewTree() // padded id -> *action
	nextActionID uint64 = 1
)

type actionKind string

const (
	kindCreateMarket    actionKind = "CreateMarket"
	kindSetParams       actionKind = "SetParams"
	kindSetOracle       actionKind = "SetOracle"
	kindSetFeeRecipient actionKind = "SetFeeRecipient"
	kindSetGuardian     actionKind = "SetGuardian"
	kindTransferOwner   actionKind = "TransferOwnership"
	kindSetDelay        actionKind = "SetDelay"
)

type action struct {
	ID       uint64
	Kind     actionKind
	Queued   int64 // when it was queued
	ETA      int64
	MarketID uint64

	// CreateMarket
	LoanToken, CollateralToken, PoolPath string
	// CreateMarket, SetParams
	Params market.Params
	// CreateMarket, SetOracle
	Window       uint32
	MaxDeviation int32
	MinLiquidity string
	// CreateMarket, SetOracle: the GnoSwap pool implementation live when the
	// action was queued, the one users could review during the delay.
	// Execute refuses if another is live by then (fifth pass V10).
	Impl string
	// SetFeeRecipient, SetGuardian, TransferOwnership, CreateMarket (fee recipient)
	Addr address
	// SetDelay
	Delay int64

	Summary string
}

func caller(cur realm) address { return cur.Previous().Address() }

func assertOwner(cur realm) {
	if caller(cur) != owner {
		panic(errNotOwner)
	}
}

func assertGuardian(cur realm) {
	c := caller(cur)
	if c != guardian && c != owner {
		panic(errNotGuardian)
	}
}

func buildParams(maxLTV, lltv, bonus, closeFactor, reserveFactor uint64,
	supplyCap, borrowCap, collateralCap, minDebt int64,
	rateBase, rateSlope1, rateSlope2, rateKink uint64,
) market.Params {
	p := market.Params{
		MaxLTV: maxLTV, LLTV: lltv, LiquidationBonus: bonus,
		CloseFactor: closeFactor, ReserveFactor: reserveFactor,
		SupplyCap: supplyCap, BorrowCap: borrowCap, CollateralCap: collateralCap, MinDebt: minDebt,
		Rate: feerate.Kinked{Base: rateBase, Slope1: rateSlope1, Slope2: rateSlope2, Kink: rateKink},
	}
	if err := p.Validate(); err != nil {
		panic(err)
	}
	if p.LLTV > MaxLLTV || p.LiquidationBonus < MinLiquidationBonus || p.LiquidationBonus > MaxBonus {
		panic(errBounds)
	}
	return p
}

// mustNotDropTooFar rejects a new LLTV more than MaxLLTVDrop below the current one.
func mustNotDropTooFar(current, next uint64) {
	if next < current && current-next > MaxLLTVDrop {
		panic(errLLTVDrop)
	}
}

// CheckLLTVChange reports whether a market's LLTV may move to lltv in one
// change ("" if so, otherwise the reason).
func CheckLLTVChange(marketID uint64, lltv uint64) string {
	current := mustGet(marketID).M.Params.LLTV
	if lltv < current && current-lltv > MaxLLTVDrop {
		return errLLTVDrop.Error()
	}
	return ""
}

// CheckOracle reports whether a pool can price a loan/collateral pair with
// these tolerances ("" if so, otherwise the reason).
func CheckOracle(poolPath, loanToken, collateralToken string, window uint32, maxDeviation int32, minLiquidity string) (reason string) {
	defer func() {
		if r := recover(); r != nil {
			if err, ok := r.(error); ok {
				reason = err.Error()
			} else {
				reason = "invalid oracle settings"
			}
		}
	}()
	if loanToken == collateralToken {
		return errPoolTokens.Error()
	}
	newOracleConfig(poolPath, loanToken, collateralToken, window, maxDeviation, minLiquidity)
	return ""
}

// CheckParams reports whether a parameter set would be accepted for a new
// market ("" if so, otherwise the reason). For governance front ends.
func CheckParams(maxLTV, lltv, bonus, closeFactor, reserveFactor uint64,
	supplyCap, borrowCap, collateralCap, minDebt int64,
	rateBase, rateSlope1, rateSlope2, rateKink uint64,
) (reason string) {
	defer func() {
		if r := recover(); r != nil {
			if err, ok := r.(error); ok {
				reason = err.Error()
			} else {
				reason = "invalid parameters"
			}
		}
	}()
	buildParams(maxLTV, lltv, bonus, closeFactor, reserveFactor, supplyCap, borrowCap, collateralCap, minDebt,
		rateBase, rateSlope1, rateSlope2, rateKink)
	return ""
}

func enqueue(a *action) uint64 {
	a.ID = nextActionID
	nextActionID++
	a.Queued = now()
	a.ETA = a.Queued + delay
	queue.Set(key(a.ID), a)
	chain.Emit("Queued", "id", key(a.ID), "kind", string(a.Kind), "eta", fmtInt(a.ETA), "summary", a.Summary)
	return a.ID
}

// ---- guardian: instant, safety-only ----

// Freeze stops new supply, borrowing and collateral deposits in a market.
// Exits and liquidations keep working.
func Freeze(cur realm, marketID uint64) {
	assertGuardian(cur)
	mustGet(marketID).M.Frozen = true
	chain.Emit("Freeze", "market", key(marketID), "frozen", "true")
}

// Unfreeze reverses Freeze. Owner only: the guardian can only make markets
// safer, never riskier.
func Unfreeze(cur realm, marketID uint64) {
	assertOwner(cur)
	mustGet(marketID).M.Frozen = false
	chain.Emit("Freeze", "market", key(marketID), "frozen", "false")
}

// Pause additionally stops withdrawals and liquidations. Repaying and adding
// collateral stay open. Fees keep accruing.
func Pause(cur realm, marketID uint64) {
	assertGuardian(cur)
	mustGet(marketID).pause(now())
	chain.Emit("Pause", "market", key(marketID), "paused", "true")
}

// Unpause reverses Pause. Owner only, and instant: a pause blocks
// withdrawals, so making users wait out the timelock would hurt them.
// Withdrawals and liquidations then reopen together after the grace, which
// lasts as long as the pause did, at most LiquidationGrace (fourth pass D1).
func Unpause(cur realm, marketID uint64) {
	assertOwner(cur)
	e := mustGet(marketID)
	if !e.M.Paused {
		// Otherwise each call would restart the grace and hold liquidations
		// off for ever on a market that looks active (review 2026-10-05).
		panic(errNotPaused)
	}
	t := now()
	// The grace lasts as long as the pause did, up to LiquidationGrace: a
	// Pause and Unpause in one transaction no longer buys an hour without
	// liquidations each time (fifth pass V26).
	grace := t - e.PausedAt
	if grace > LiquidationGrace {
		grace = LiquidationGrace
	}
	e.M.Paused = false
	e.UnpausedAt = t
	e.LiquidationsFrom = t + grace
	chain.Emit("Pause", "market", key(marketID), "paused", "false", "liquidations_from", fmtInt(e.LiquidationsFrom))
}

// PauseAll pauses every market in one call.
func PauseAll(cur realm) {
	assertGuardian(cur)
	t := now()
	marketsByID.Iterate("", "", func(k string, v any) bool {
		v.(*entry).pause(t)
		chain.Emit("Pause", "market", k, "paused", "true")
		return false
	})
}

// Cancel drops a queued action. The guardian can veto the owner this way,
// except for guardian and owner changes, or a stolen guardian key could keep
// itself in place forever.
func Cancel(cur realm, actionID uint64) {
	assertGuardian(cur)
	v := queue.Get(key(actionID))
	if v == nil {
		panic(errNoAction)
	}
	if k := v.(*action).Kind; caller(cur) != owner && (k == kindSetGuardian || k == kindTransferOwner) {
		panic(errNoVeto)
	}
	queue.Remove(key(actionID))
	chain.Emit("Cancelled", "id", key(actionID))
}

// RevokeGuardian instantly makes the owner the guardian. It only removes
// power, so it needs no timelock; it is the remedy for a stolen guardian key.
// It also removes the only veto on the owner's queued changes, so each of
// them restarts a full delay from now: users see the revocation and can leave
// before any change it unblocks applies (fifth pass V9).
func RevokeGuardian(cur realm) {
	assertOwner(cur)
	if guardian != owner {
		t := now()
		queue.Iterate("", "", func(k string, v any) bool {
			if a := v.(*action); a.ETA < t+delay {
				a.ETA = t + delay
				chain.Emit("Delayed", "id", k, "eta", fmtInt(a.ETA), "reason", "guardian revoked")
			}
			return false
		})
	}
	guardian = owner
	chain.Emit("GuardianRevoked", "guardian", owner.String())
}

// ---- owner: queued behind the timelock ----

// QueueCreateMarket proposes a new market. WAD fields use 1e18 = 100%;
// caps are in base units; feeRecipient receives the reserve factor as supply.
func QueueCreateMarket(cur realm,
	loanToken, collateralToken, poolPath string, window uint32, maxDeviation int32, minLiquidity string,
	maxLTV, lltv, bonus, closeFactor, reserveFactor uint64,
	supplyCap, borrowCap, collateralCap, minDebt int64,
	rateBase, rateSlope1, rateSlope2, rateKink uint64,
	feeRecipient address,
) uint64 {
	assertOwner(cur)
	if loanToken == collateralToken {
		panic(errPoolTokens)
	}
	grc20reg.MustGet(loanToken)
	grc20reg.MustGet(collateralToken)
	cfg := newOracleConfig(poolPath, loanToken, collateralToken, window, maxDeviation, minLiquidity) // validate now
	if !feeRecipient.IsValid() {
		panic(errBadAddress)
	}
	return enqueue(&action{
		Kind: kindCreateMarket, LoanToken: loanToken, CollateralToken: collateralToken,
		PoolPath: poolPath, Window: window, MaxDeviation: maxDeviation, MinLiquidity: minLiquidity, Addr: feeRecipient,
		Impl: cfg.Impl,
		Params: buildParams(maxLTV, lltv, bonus, closeFactor, reserveFactor,
			supplyCap, borrowCap, collateralCap, minDebt, rateBase, rateSlope1, rateSlope2, rateKink),
		Summary: "borrow " + loanToken + " against " + collateralToken,
	})
}

// QueueSetParams proposes new risk parameters for a market.
func QueueSetParams(cur realm, marketID uint64,
	maxLTV, lltv, bonus, closeFactor, reserveFactor uint64,
	supplyCap, borrowCap, collateralCap, minDebt int64,
	rateBase, rateSlope1, rateSlope2, rateKink uint64,
) uint64 {
	assertOwner(cur)
	mustNotDropTooFar(mustGet(marketID).M.Params.LLTV, lltv)
	return enqueue(&action{
		Kind: kindSetParams, MarketID: marketID,
		Params: buildParams(maxLTV, lltv, bonus, closeFactor, reserveFactor,
			supplyCap, borrowCap, collateralCap, minDebt, rateBase, rateSlope1, rateSlope2, rateKink),
		Summary: "new risk parameters for market " + key(marketID),
	})
}

// QueueSetOracle proposes a new TWAP window, deviation tolerance and pool
// liquidity floor (in-range liquidity, decimal; "0" = off), and optionally a new pool (poolPath "" keeps the current one). A new pool must
// pair the same two tokens; this is the remedy if GnoSwap migrates the pool.
func QueueSetOracle(cur realm, marketID uint64, poolPath string, window uint32, maxDeviation int32, minLiquidity string) uint64 {
	assertOwner(cur)
	e := mustGet(marketID)
	c := e.Oracle
	if poolPath == "" {
		c.setTolerances(window, maxDeviation, minLiquidity) // validate now
	} else {
		c = newOracleConfig(poolPath, e.LoanToken, e.CollateralToken, window, maxDeviation, minLiquidity)
	}
	return enqueue(&action{Kind: kindSetOracle, MarketID: marketID, PoolPath: poolPath,
		Window: window, MaxDeviation: maxDeviation, MinLiquidity: minLiquidity, Impl: c.Impl,
		Summary: "oracle " + poolPath + " window " + strconv.FormatUint(uint64(window), 10) + "s for market " + key(marketID) +
			", pool implementation " + c.Impl})
}

// QueueSetFeeRecipient proposes a new fee recipient for a market.
func QueueSetFeeRecipient(cur realm, marketID uint64, recipient address) uint64 {
	assertOwner(cur)
	mustGet(marketID)
	if !recipient.IsValid() {
		panic(errBadAddress)
	}
	return enqueue(&action{Kind: kindSetFeeRecipient, MarketID: marketID, Addr: recipient,
		Summary: "fee recipient " + recipient.String() + " for market " + key(marketID)})
}

// QueueSetGuardian proposes a new guardian.
func QueueSetGuardian(cur realm, newGuardian address) uint64 {
	assertOwner(cur)
	if !newGuardian.IsValid() {
		panic(errBadAddress)
	}
	return enqueue(&action{Kind: kindSetGuardian, Addr: newGuardian, Summary: "guardian " + newGuardian.String()})
}

// QueueTransferOwnership proposes a new owner, who must then AcceptOwnership.
func QueueTransferOwnership(cur realm, newOwner address) uint64 {
	assertOwner(cur)
	if !newOwner.IsValid() {
		panic(errBadAddress)
	}
	return enqueue(&action{Kind: kindTransferOwner, Addr: newOwner, Summary: "owner " + newOwner.String()})
}

// QueueSetDelay proposes a new timelock delay (never below MinDelay).
func QueueSetDelay(cur realm, seconds int64) uint64 {
	assertOwner(cur)
	if seconds < MinDelay || seconds > MaxDelay {
		panic(errDelay)
	}
	return enqueue(&action{Kind: kindSetDelay, Delay: seconds, Summary: "delay " + fmtInt(seconds) + "s"})
}

// Execute applies a queued action once its timelock has passed.
func Execute(cur realm, actionID uint64) uint64 {
	assertOwner(cur)
	v := queue.Get(key(actionID))
	if v == nil {
		panic(errNoAction)
	}
	a := v.(*action)
	t := now()
	if t < a.ETA {
		panic(errNotReady)
	}
	if t > a.ETA+GracePeriod {
		panic(errExpired)
	}
	// Checks that only read state run while the action is still queued.
	switch a.Kind {
	case kindCreateMarket:
		mustSameImpl(a)
	case kindSetParams:
		mustLeaveFirst(mustGet(a.MarketID), a, t)
	case kindSetOracle:
		mustLeaveFirst(mustGet(a.MarketID), a, t)
		mustSameImpl(a)
	}
	queue.Remove(key(actionID))

	var created uint64
	switch a.Kind {
	case kindCreateMarket:
		created = nextID
		nextID++
		marketsByID.Set(key(created), &entry{
			ID: created, LoanToken: a.LoanToken, CollateralToken: a.CollateralToken,
			Oracle: newOracleConfig(a.PoolPath, a.LoanToken, a.CollateralToken, a.Window, a.MaxDeviation, a.MinLiquidity),
			M:      market.New(a.Params, a.Addr, t),
		})
	case kindSetParams:
		m := mustGet(a.MarketID).M
		// Re-checked against the LLTV in force now: two queued cuts must not stack.
		mustNotDropTooFar(m.Params.LLTV, a.Params.LLTV)
		m.Accrue(t) // fees up to now are charged at the old rates
		m.Params = a.Params
	case kindSetOracle:
		e := mustGet(a.MarketID)
		if a.PoolPath == "" {
			e.Oracle.setTolerances(a.Window, a.MaxDeviation, a.MinLiquidity)
		} else {
			e.Oracle = newOracleConfig(a.PoolPath, e.LoanToken, e.CollateralToken, a.Window, a.MaxDeviation, a.MinLiquidity)
		}
	case kindSetFeeRecipient:
		m := mustGet(a.MarketID).M
		m.Accrue(t) // fees earned so far go to the old recipient
		m.FeeRecipient = a.Addr
	case kindSetGuardian:
		guardian = a.Addr
	case kindTransferOwner:
		pendingOwner = a.Addr
	case kindSetDelay:
		delay = a.Delay
	}
	chain.Emit("Executed", "id", key(actionID), "kind", string(a.Kind), "market", key(created+a.MarketID))
	return created
}

// mustLeaveFirst refuses a risk change while its market is paused, and until
// one full delay after withdrawals reopened, if they were closed at any time
// after the change was queued (a pause and the grace after it: withdrawals
// reopen at LiquidationsFrom). An owner could otherwise pause (instantly),
// queue a change, and let it apply while withdrawals were blocked for the
// whole delay, which breaks the promise that users can see a change coming and
// leave first (fifth pass V9, fourth pass D1).
func mustLeaveFirst(e *entry, a *action, t int64) {
	if e.M.Paused || (e.LiquidationsFrom > a.Queued && t < e.LiquidationsFrom+delay) {
		panic(errLeaveFirst)
	}
}

// mustSameImpl refuses an oracle approval when GnoSwap's pool implementation
// is no longer the one live when the action was queued: the pin must name
// code users could review during the delay (fifth pass V10).
func mustSameImpl(a *action) {
	if liveImpl() != a.Impl {
		panic(errImplChanged)
	}
}

// AcceptOwnership completes a queued ownership transfer.
func AcceptOwnership(cur realm) {
	if pendingOwner == "" || caller(cur) != pendingOwner {
		panic(errNotPending)
	}
	// If the old owner also held the guardian role (the launch shape), it
	// moves too: a key being retired, possibly because it leaked, must not
	// keep the power to pause (third pass #3). A separate guardian stays.
	if guardian == owner {
		guardian = pendingOwner
		chain.Emit("GuardianRevoked", "guardian", guardian.String())
	}
	// Changes the old owner queued die with its ownership: the new owner
	// must not inherit, nor anyone be able to run, a retiring key's plans
	// (review 2026-10-05: a second queued transfer could take the markets).
	var stale []string
	queue.Iterate("", "", func(k string, _ any) bool {
		stale = append(stale, k)
		return false
	})
	for _, k := range stale {
		queue.Remove(k)
		chain.Emit("Cancelled", "id", k, "reason", "owner changed")
	}
	owner, pendingOwner = pendingOwner, ""
	chain.Emit("OwnershipTransferred", "owner", owner.String())
}

// Owner, Guardian and Delay expose the admin state.
func Owner() address    { return owner }
func Guardian() address { return guardian }
func Delay() int64      { return delay }
