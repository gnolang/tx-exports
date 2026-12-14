// Package gena lets AI agents manage GnoSwap positions and pays them only
// when they beat doing nothing.
//
// An owner deposits a position NFT and sets rules. A bonded agent may move the
// range within those rules. Each move is scored after a fixed period against
// what the position would have been worth had it been left alone. If the move
// helped, the agent gets a share of the gain. If it hurt, the owner gets the
// same share of the loss from the agent's bond.
//
// Agents can only move a range. Only the owner can withdraw.
package gena

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	recentWindow uint32 = 60  // seconds of oracle history behind the "current" price
	settleWindow uint32 = 300 // seconds averaged at the end of a scoring period
	maxDeviation int32  = 100 // ticks the spot price may sit from the recent average

	MinPeriod   int64 = 600
	MaxPeriod   int64 = 7 * 24 * 3600
	MaxShareBps int64 = 5000
	MinBondBps  int64 = 50
	MaxBondBps  int64 = 5000
	MaxSlipBps  int64 = 200

	// forceDelay is how long after a period ends an owner must wait before
	// leaving without a score. Anyone can settle in the meantime, so this only
	// matters when settling is impossible, such as during a GnoSwap halt.
	forceDelay int64 = 3 * 24 * 3600

	// minHistory is how many price observations a pool must keep. With few, an
	// agent about to lose could trade until the prices a settlement needs are
	// gone. Anyone can extend a pool's history through GnoSwap.
	minHistory uint16 = 30

	maxReason   = 200
	maxName     = 32
	historyKept = 20

	shadowDivide int64 = 1000 // a shadow position is about 1/1000 of the real one
	shadowMin    int64 = 1000 // and at least this many base units
)

// Outcomes of a settled move.
const (
	Won    = "won"
	Lost   = "lost"
	Even   = "even"
	Waived = "waived" // the owner left early while the agent was behind
)

// Rules are what an owner decides for a vault.
type Rules struct {
	Rev       int64   // goes up on every change; agents name the one they accept
	Agent     address // the only agent allowed, or empty for any bonded agent
	QuoteIs0  bool    // value the position, the bond and the score in token0
	MaxOffset int32   // ticks the centre of a new range may sit from the price
	MinWidth  int32   // ticks
	MaxWidth  int32   // ticks
	SlipBps   int64   // the most a swap may lose against the oracle price
	PeriodSec int64   // how long a move is scored for
	ShareBps  int64   // agent's share of a gain, and of a loss
	BondBps   int64   // bond locked per move, as a share of position value
}

// Move is one range change and its score.
type Move struct {
	Agent              address
	Reason             string
	At, EndsAt         int64
	OldLower, OldUpper int32
	NewLower, NewUpper int32
	OldLiq, NewLiq     string
	Sell0              bool
	SwapIn, SwapOut    int64
	Back0, Back1       int64 // tokens that did not fit, sent to the owner
	Bond               int64
	ShareBps           int64

	// Filled in by the settlement, in quote token base units.
	Outcome              string
	SettledAt            int64
	PriceTick            int32
	Managed, Alone       int64
	AgentPaid, OwnerPaid int64

	shadowLiq string
	old, both snapshot // fee data when the move was made
}

// Vault is one deposited position.
type Vault struct {
	ID             uint64
	Owner          address
	PoolKey        string
	Token0, Token1 string
	Fee            uint32
	Lower, Upper   int32
	Rules          Rules
	Paused         bool
	MoveCount      int

	shadowID uint64
	live     *Move
	history  []*Move // newest last
}

// Record is an agent's public track record.
type Record struct {
	Agent                          address
	Name                           string
	Moves, Won, Lost, Even, Waived int
	NetPPM                         int64 // sum of every score, in millionths of position value
}

// Bond is an agent's stake in one token.
type Bond struct {
	Free, Locked int64
}

var (
	vaults   = avl.NewTree() // position id -> *Vault
	bonds    = avl.NewTree() // agent/token -> *Bond
	records  = avl.NewTree() // agent -> *Record
	selfAddr address
	selfPath string
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = cur.PkgPath()
}

// ---- Owner

// Deposit puts a position under Gena. The caller must own it and must first
// approve this realm for it in GnoSwap's gnft realm. See Rules for the
// arguments. An empty agent lets any bonded agent manage the position.
func Deposit(
	cur realm, id uint64, agent address, quoteIs0 bool,
	maxOffset, minWidth, maxWidth int32,
	slipBps, periodSec, shareBps, bondBps int64,
) {
	owner := cur.Previous().Address()
	if vaults.Has(key(id)) {
		panic("position already deposited")
	}
	if ownerOf(id) != owner {
		panic("refused: only the position's owner can deposit it")
	}
	if liquidityOf(id) == "0" {
		panic("position has no liquidity")
	}
	r := Rules{1, agent, quoteIs0, maxOffset, minWidth, maxWidth, slipBps, periodSec, shareBps, bondBps}
	checkRules(r)

	v := &Vault{ID: id, Owner: owner, PoolKey: poolKeyOf(id), Rules: r}
	v.Token0, v.Token1, v.Fee = splitPoolKey(v.PoolKey)
	v.Lower, v.Upper = ticksOf(id)
	if !keepsHistory(v.PoolKey) {
		panic(ufmt.Sprintf("refused: this pool must keep %d price observations, extend it first with IncreaseObservationCardinalityNext", minHistory))
	}
	takeNFT(cur, owner, id)
	vaults.Set(key(id), v)
	chain.Emit("Deposit", "id", key(id), "owner", owner.String(), "pool", v.PoolKey)
}

// SetRules replaces a vault's rules. It is refused while a move is being
// scored, so terms never change under an agent.
func SetRules(
	cur realm, id uint64, agent address, quoteIs0 bool,
	maxOffset, minWidth, maxWidth int32,
	slipBps, periodSec, shareBps, bondBps int64,
) {
	v := ownedVault(cur, id)
	if v.live != nil {
		panic("refused: a move is being scored")
	}
	r := Rules{v.Rules.Rev + 1, agent, quoteIs0, maxOffset, minWidth, maxWidth, slipBps, periodSec, shareBps, bondBps}
	checkRules(r)
	v.Rules = r
	chain.Emit("SetRules", "id", key(id), "rev", i64(r.Rev))
}

// SetPaused stops or allows new moves. A move already made is still scored.
func SetPaused(cur realm, id uint64, paused bool) {
	ownedVault(cur, id).Paused = paused
	chain.Emit("SetPaused", "id", key(id), "paused", strconv.FormatBool(paused))
}

// Withdraw returns the position to its owner, at any time. A move still being
// scored is settled first. Leaving before the period ends still pays an agent
// who is ahead, but never costs one who is behind: every move starts behind by
// its swap costs, so otherwise an owner could withdraw at once to take a bond.
func Withdraw(cur realm, id uint64) {
	v := ownedVault(cur, id)
	if v.live != nil {
		if time.Now().Unix() >= v.live.EndsAt {
			settle(cur, v, endTick(v), false)
		} else {
			settle(cur, v, recentTick(v.PoolKey), true)
		}
	}
	release(cur, v)
}

// ForceWithdraw returns the position without scoring its last move. It exists
// so that nothing can trap a position, and opens only once a move has gone
// unsettled for days.
func ForceWithdraw(cur realm, id uint64) {
	v := ownedVault(cur, id)
	if m := v.live; m != nil {
		if time.Now().Unix() < m.EndsAt+forceDelay {
			panic("refused: use Withdraw, this move can still be settled")
		}
		b := bondOf(m.Agent, v.quote())
		b.Locked -= m.Bond
		b.Free += m.Bond
		v.live = nil
		giveNFT(cur, v.Owner, v.shadowID)
	}
	release(cur, v)
}

func release(cur realm, v *Vault) {
	vaults.Remove(key(v.ID))
	giveNFT(cur, v.Owner, v.ID)
	chain.Emit("Withdraw", "id", key(v.ID), "owner", v.Owner.String())
}

// ---- Agent

// PostBond adds to the caller's stake. The caller must first approve this
// realm to spend the token.
func PostBond(cur realm, token string, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	agent := cur.Previous().Address()
	pull(cur, token, agent, amount)
	bondOf(agent, token).Free += amount
	recordOf(agent)
	chain.Emit("PostBond", "agent", agent.String(), "token", token, "amount", i64(amount))
}

// WithdrawBond returns stake that is not locked behind a move.
func WithdrawBond(cur realm, token string, amount int64) {
	agent := cur.Previous().Address()
	b := bondOf(agent, token)
	if amount <= 0 || amount > b.Free {
		panic(ufmt.Sprintf("refused: free bond is %d", b.Free))
	}
	b.Free -= amount
	send(cur, token, agent, amount)
	chain.Emit("WithdrawBond", "agent", agent.String(), "token", token, "amount", i64(amount))
}

// SetName sets the name shown beside the caller's track record.
func SetName(cur realm, name string) {
	if len(name) > maxName {
		panic("name is too long")
	}
	for _, c := range name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == ' ') {
			panic("name may only use letters, digits, spaces and dashes")
		}
	}
	recordOf(cur.Previous().Address()).Name = name
}

// Rebalance moves a vault to a new range. rev is the rules revision the agent
// agreed to. amountIn may be 0 to skip the swap. The swap must return at least
// minOut and at least what the owner's slippage rule allows.
func Rebalance(
	cur realm, id uint64, rev int64, newLower, newUpper int32,
	sell0 bool, amountIn, minOut int64, reason string,
) {
	agent := cur.Previous().Address()
	v := mustVault(id)
	r := v.Rules
	now := time.Now().Unix()

	switch {
	case r.Agent != "" && r.Agent != agent:
		panic("refused: this owner chose another agent")
	case v.Paused:
		panic("refused: vault is paused")
	case v.live != nil:
		panic("refused: the last move is still being scored")
	case rev != r.Rev:
		panic(ufmt.Sprintf("refused: rules are at revision %d", r.Rev))
	case len(reason) == 0 || len(reason) > maxReason:
		panic(ufmt.Sprintf("refused: give a reason of at most %d bytes", maxReason))
	case newLower == v.Lower && newUpper == v.Upper:
		panic("refused: that is already the range")
	case newUpper <= newLower || newUpper-newLower < r.MinWidth || newUpper-newLower > r.MaxWidth:
		panic(ufmt.Sprintf("refused: width %d is outside %d to %d ticks", newUpper-newLower, r.MinWidth, r.MaxWidth))
	case amountIn < 0 || minOut < 0:
		panic("refused: negative amount")
	}

	avg := recentTick(v.PoolKey)
	if d := abs32(spotTick(v.PoolKey) - avg); d > maxDeviation {
		panic(ufmt.Sprintf("refused: price is %d ticks from its average, limit %d", d, maxDeviation))
	}
	if d := abs32((newLower+newUpper)/2 - avg); d > r.MaxOffset {
		panic(ufmt.Sprintf("refused: new range is centred %d ticks from the price, limit %d", d, r.MaxOffset))
	}

	m := &Move{
		Agent: agent, Reason: reason, At: now, EndsAt: now + r.PeriodSec,
		OldLower: v.Lower, OldUpper: v.Upper, NewLower: newLower, NewUpper: newUpper,
		OldLiq: liquidityOf(id), Sell0: sell0, SwapIn: amountIn, ShareBps: r.ShareBps,
	}
	avgSqrt := gnsmath.TickMathGetSqrtRatioAtTick(avg)

	// 1. Lock the bond.
	p0, p1 := principal(m.OldLiq, m.OldLower, m.OldUpper, avgSqrt)
	m.Bond = muldiv(value(r.QuoteIs0, avgSqrt, p0, p1), r.BondBps, 10000) + 1
	b := bondOf(agent, v.quote())
	if b.Free < m.Bond {
		panic(ufmt.Sprintf("refused: this move needs a bond of %d, free bond is %d", m.Bond, b.Free))
	}
	b.Free -= m.Bond
	b.Locked += m.Bond

	// 2. Take the liquidity out. Fees earned so far are the owner's and are
	// not part of the score.
	fee0, fee1, have0, have1 := takeOut(cur, id, m.OldLiq)
	send(cur, v.Token0, v.Owner, fee0)
	send(cur, v.Token1, v.Owner, fee1)

	// 3. Leave a shadow in the old range. Without it GnoSwap forgets the fee
	// data the score needs.
	var used0, used1 int64
	m.shadowLiq, used0, used1 = placeShadow(cur, v, have0, have1)
	have0 -= used0
	have1 -= used1

	// 4. Swap, if asked.
	if amountIn > 0 {
		if sell0 && amountIn > have0 || !sell0 && amountIn > have1 {
			panic("refused: swap is larger than the position")
		}
		if floor := swapFloor(v, sell0, avgSqrt, amountIn); floor > minOut {
			minOut = floor
		}
		m.SwapOut = swap(cur, v, sell0, amountIn, minOut)
		if sell0 {
			have0 -= amountIn
			have1 += m.SwapOut
		} else {
			have1 -= amountIn
			have0 += m.SwapOut
		}
	}

	// 5. Put everything else back in the new range.
	m.NewLiq, used0, used1 = reposition(cur, v, id, newLower, newUpper, have0, have1)
	m.Back0, m.Back1 = have0-used0, have1-used1
	send(cur, v.Token0, v.Owner, m.Back0)
	send(cur, v.Token1, v.Owner, m.Back1)

	// 6. Start the clock.
	m.old = readSnapshot(v.PoolKey, m.OldLower, m.OldUpper)
	if lo, up, ok := overlap(m); ok {
		m.both = readSnapshot(v.PoolKey, lo, up)
	}
	v.Lower, v.Upper = newLower, newUpper
	v.live = m
	v.MoveCount++
	recordOf(agent).Moves++

	chain.Emit("Rebalance",
		"id", key(id), "agent", agent.String(),
		"oldLower", i32(m.OldLower), "oldUpper", i32(m.OldUpper),
		"newLower", i32(newLower), "newUpper", i32(newUpper),
		"swapIn", i64(amountIn), "swapOut", i64(m.SwapOut),
		"bond", i64(m.Bond), "endsAt", i64(m.EndsAt), "reason", reason)
}

// ---- Anyone

// Settle scores a move once its period is over. Anyone can call it.
func Settle(cur realm, id uint64) {
	v := mustVault(id)
	if v.live == nil {
		panic("nothing to settle")
	}
	if left := v.live.EndsAt - time.Now().Unix(); left > 0 {
		panic(ufmt.Sprintf("refused: still being scored for %d seconds", left))
	}
	settle(cur, v, endTick(v), false)
}

func settle(cur realm, v *Vault, tick int32, early bool) {
	m := v.live
	managed, alone := score(v, tick)
	m.SettledAt, m.PriceTick = time.Now().Unix(), tick
	m.Managed, m.Alone = managed, alone

	rec := recordOf(m.Agent)
	b := bondOf(m.Agent, v.quote())
	share := muldiv(u256.NewUintFromInt64(abs64(managed-alone)), m.ShareBps, 10000)

	switch {
	case managed > alone:
		m.Outcome = Won
		rec.Won++
		m.AgentPaid = payAgent(cur, v, tick, share)
	case managed < alone && early:
		m.Outcome = Waived
		rec.Waived++
	case managed < alone:
		m.Outcome = Lost
		rec.Lost++
		m.OwnerPaid = min64(share, m.Bond)
		send(cur, v.quote(), v.Owner, m.OwnerPaid)
	default:
		m.Outcome = Even
		rec.Even++
	}
	b.Locked -= m.Bond
	b.Free += m.Bond - m.OwnerPaid
	if alone > 0 && m.Outcome != Waived {
		rec.NetPPM += scorePPM(managed, alone)
	}

	// The shadow has done its job. Its tokens were always the owner's.
	f0, f1, a0, a1 := takeOut(cur, v.shadowID, m.shadowLiq)
	send(cur, v.Token0, v.Owner, f0+a0)
	send(cur, v.Token1, v.Owner, f1+a1)

	v.live = nil
	v.history = append(v.history, m)
	if len(v.history) > historyKept {
		v.history = append([]*Move{}, v.history[1:]...)
	}
	chain.Emit("Settle",
		"id", key(v.ID), "agent", m.Agent.String(), "outcome", m.Outcome,
		"managed", i64(managed), "alone", i64(alone),
		"agentPaid", i64(m.AgentPaid), "ownerPaid", i64(m.OwnerPaid))
}

// payAgent gives the agent its share by cashing in that much of the position,
// so it is paid in both pool tokens and nothing has to be sold.
func payAgent(cur realm, v *Vault, tick int32, share int64) int64 {
	m := v.live
	sqrt := gnsmath.TickMathGetSqrtRatioAtTick(tick)
	p0, p1 := principal(m.NewLiq, m.NewLower, m.NewUpper, sqrt)
	whole := value(v.Rules.QuoteIs0, sqrt, p0, p1)
	if share <= 0 || whole.IsZero() {
		return 0
	}
	part := u256.NewUintFromInt64(share)
	if part.Gt(whole) {
		part = whole
	}
	liq := u256.MulDiv(u256.MustFromDecimal(m.NewLiq), part, whole)
	if liq.IsZero() {
		return 0
	}
	f0, f1, a0, a1 := takeOut(cur, v.ID, liq.ToString())
	send(cur, v.Token0, v.Owner, f0)
	send(cur, v.Token1, v.Owner, f1)
	send(cur, v.Token0, m.Agent, a0)
	send(cur, v.Token1, m.Agent, a1)
	return toInt64(part)
}

// ---- Helpers

func (v *Vault) quote() string {
	if v.Rules.QuoteIs0 {
		return v.Token0
	}
	return v.Token1
}

func checkRules(r Rules) {
	switch {
	case r.Agent != "" && !r.Agent.IsValid():
		panic("bad agent address")
	case r.MinWidth <= 0 || r.MaxWidth < r.MinWidth:
		panic("bad width limits")
	case r.MaxOffset < 0:
		panic("bad offset limit")
	case r.SlipBps <= 0 || r.SlipBps > MaxSlipBps:
		panic(ufmt.Sprintf("slippage must be 1 to %d bps", MaxSlipBps))
	case r.PeriodSec < MinPeriod || r.PeriodSec > MaxPeriod:
		panic(ufmt.Sprintf("period must be %d to %d seconds", MinPeriod, MaxPeriod))
	case r.ShareBps <= 0 || r.ShareBps > MaxShareBps:
		panic(ufmt.Sprintf("share must be 1 to %d bps", MaxShareBps))
	case r.BondBps < MinBondBps || r.BondBps > MaxBondBps:
		panic(ufmt.Sprintf("bond must be %d to %d bps", MinBondBps, MaxBondBps))
	}
}

func mustVault(id uint64) *Vault {
	v, ok := vaults.Get(key(id)).(*Vault)
	if !ok {
		panic("no such vault")
	}
	return v
}

// ownedVault is called only with a crossing function's own cur.
func ownedVault(cur realm, id uint64) *Vault {
	v := mustVault(id)
	if cur.Previous().Address() != v.Owner {
		panic("refused: only the owner can do this")
	}
	return v
}

func bondOf(agent address, token string) *Bond {
	k := bondKey(agent, token)
	if b, ok := bonds.Get(k).(*Bond); ok {
		return b
	}
	b := &Bond{}
	bonds.Set(k, b)
	return b
}

func recordOf(agent address) *Record {
	if r, ok := records.Get(agent.String()).(*Record); ok {
		return r
	}
	r := &Record{Agent: agent}
	records.Set(agent.String(), r)
	return r
}

func scorePPM(managed, alone int64) int64 {
	p := muldiv(u256.NewUintFromInt64(abs64(managed-alone)), 1000000, alone)
	if managed < alone {
		return -p
	}
	return p
}

func bondKey(agent address, token string) string { return agent.String() + "/" + token }
func key(id uint64) string                       { return strconv.FormatUint(id, 10) }
func i64(n int64) string                         { return strconv.FormatInt(n, 10) }
func i32(n int32) string                         { return strconv.FormatInt(int64(n), 10) }

func abs32(n int32) int32 {
	if n < 0 {
		return -n
	}
	return n
}

func abs64(n int64) int64 {
	if n < 0 {
		return -n
	}
	return n
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func check(err error) {
	if err != nil {
		panic(err)
	}
}
