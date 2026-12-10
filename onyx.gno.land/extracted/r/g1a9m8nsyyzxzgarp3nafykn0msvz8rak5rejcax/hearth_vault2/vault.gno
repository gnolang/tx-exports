// Package hearth_vault2 is the Hearth vault realm, version 2 (adds pause, resume,
// edit, moving between reserve and staked, an on-chain activity log and richer
// read functions for the app).
//
// Package hearth_vault is the Hearth vault realm. Depositors stake GNS through
// GnoSwap's governance staker; the earnings (protocol fees) are tracked in a
// separate ledger and pay standing orders. The deposit is never used to pay an
// order unless that order explicitly allows a capped amount of capital.
package hearth_vault2

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"chain"

	"gno.land/p/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearthacct"
	"gno.land/p/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearthrules"
	hguard "gno.land/r/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearth_guard"
	payees "gno.land/r/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearth_payees2"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
	"gno.land/r/gnoswap/gov/staker"
)

const (
	GNS    = "gno.land/r/gnoswap/gns.GNS"
	WUGNOT = "gno.land/r/gnoland/wugnot.wugnot"

	// GnoSwap governance staker (proxy realm) address; GNS allowances go here.
	StakerAddr address = "g1em9s40nfrwd2aqn9ypjv7d9x9z9c8uk5uxrza9"

	// This realm's own address, derived from its deployed path
	// gno.land/r/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearth_vault2.
	VaultAddr address = "g13p5u78lrgu09m9g5p66rhv0r3y2skar63nhpc9"

	MaxOrders   = 10
	MinTickSecs = 30

	KindFixed   = 0
	KindPercent = 1

	StateActive    = 0
	StatePaused    = 1
	StateCancelled = 2
)

// Order is one standing order.
type Order struct {
	ID           int
	Payee        address
	Token        string
	Kind         int   // KindFixed or KindPercent
	Amount       int64 // fixed amount, or basis points for percent orders
	PeriodSecs   int64
	NextDue      int64
	Funding      int // hearthacct.YieldOnly or hearthacct.YieldThenCapital
	CapCap       int64
	ReserveFloor int64
	State        int
	PausedBy     string // "", "owner" or "guard"
	Arrears      int64
	SeenEarned   int64 // owner's earned yield in Token when this order last ran
	Paid         int64
}

// Account is one depositor.
type Account struct {
	Acc           *hearthacct.Owner
	Orders        []*Order
	NextID        int
	Earned        map[string]int64 // yield ever credited, per token
	CapitalUsed   int64
	Exiting       int64
	ExitToReserve int64 // part of Exiting that returns to the reserve, not the wallet
	ExitReadyAt   int64
	LastTick      int64

	Mandate        hearthrules.Mandate
	LastYieldAt    int64
	DepositsPaused bool
	GuardTriggered string           // last rule that fired, for the dashboard
	BreakGlassHash string           // hex SHA-256 of the owner's secret ("" = not set up)
	Frozen         bool             // true once break-glass has run: owner-key actions are locked
	BreakDest      address          // where break-glass proceeds go, fixed at reveal
	YieldSpent     map[string]int64 // yield paid out, per token (for Audit)
}

var (
	pool     = hearthacct.NewPool()
	accts    = map[address]*Account{}
	owners   []address
	tokens   = []string{GNS, WUGNOT}
	harvest  int64 // times Harvest ran
	readyGNS int64 // collected from GnoSwap after a lockup, waiting to be claimed
	commits  = map[string]*Commit{}
	payments int64 // payments made (OrderPaid or OrderPartial)
	lastRun  int64 // last time Tick ran for anyone
	logbuf   []LogEntry
)

// MinRevealDelay is how long a break-glass commit must wait before it can be
// revealed, so a reveal never lands in the same moment as its commit.
const MinRevealDelay = 10

// Commit is a pending break-glass commit, keyed by owner and committer.
type Commit struct {
	Hash string
	At   int64
}

// LogEntry is one line of the on-chain activity log. The log keeps the last
// MaxLog entries so an app can show recent activity without an indexer.
type LogEntry struct {
	At     int64
	Kind   string
	Owner  address
	ID     int
	Amount int64
	Token  string
	Extra  string
}

const MaxLog = 200

func logEvent(kind string, owner address, id int, amount int64, token, extra string) {
	logbuf = append(logbuf, LogEntry{At: time.Now().Unix(), Kind: kind, Owner: owner, ID: id, Amount: amount, Token: token, Extra: extra})
	if len(logbuf) > MaxLog {
		logbuf = logbuf[len(logbuf)-MaxLog:]
	}
}

func clean(s string) string {
	out := ""
	for _, r := range s {
		if r == ';' || r == '|' || r == '\n' {
			r = ' '
		}
		out += string(r)
	}
	return out
}

func hashHex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func requireLive(a *Account) {
	if a.Frozen {
		panic("account is frozen by break-glass")
	}
}

func supported(tok string) bool { return tok == GNS || tok == WUGNOT }

func balanceOf(tok string, who address) int64 {
	if tok == GNS {
		return gns.BalanceOf(who)
	}
	return wugnot.BalanceOf(who)
}

func send(cur realm, tok string, to address, amt int64) {
	if tok == GNS {
		gns.Transfer(cross(cur), to, amt)
		return
	}
	wugnot.Transfer(cross(cur), to, amt)
}

func account(who address) *Account {
	a, ok := accts[who]
	if !ok {
		a = &Account{Acc: hearthacct.NewOwner(), Earned: map[string]int64{}, YieldSpent: map[string]int64{}, NextID: 1}
		accts[who] = a
		owners = append(owners, who)
	}
	return a
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }

// settle credits an account with yield earned since its last checkpoint and
// records how much was newly earned per token.
func settle(a *Account) {
	for _, tok := range tokens {
		before := a.Acc.Credited[tok]
		if err := pool.Settle(a.Acc, tok); err != nil {
			panic(err.Error())
		}
		if got := a.Acc.Credited[tok] - before; got > 0 {
			a.Earned[tok] += got
			a.LastYieldAt = time.Now().Unix()
		}
	}
}

// Deposit pulls amount GNS from the caller (who must have approved this realm
// first), keeps `reserve` of it liquid and stakes the rest in GnoSwap.
func Deposit(cur realm, amount, reserve int64) {
	caller := cur.Previous().Address()
	if amount <= 0 || reserve < 0 || reserve > amount {
		panic("bad amounts")
	}
	self := cur.Address()
	a := account(caller)
	requireLive(a)
	if a.DepositsPaused {
		panic("deposits are paused by a safety rule")
	}
	gns.TransferFrom(cross(cur), caller, self, amount)

	a.Acc.Reserve += amount
	if a.LastYieldAt == 0 {
		a.LastYieldAt = time.Now().Unix()
	}
	toStake := amount - reserve
	if toStake > 0 {
		if err := pool.Stake(a.Acc, toStake); err != nil {
			panic(err.Error())
		}
		gns.Approve(cross(cur), StakerAddr, toStake)
		staker.Delegate(cross(cur), self, toStake, "")
	}
	chain.Emit("Deposited", "owner", caller.String(), "amount", i64(amount), "reserve", i64(reserve))
	logEvent("Deposit", caller, 0, amount, GNS, i64(reserve))
}

// Harvest collects new protocol-fee rewards from GnoSwap and shares them
// among stakers. Permissionless.
func Harvest(cur realm) {
	self := cur.Address()
	_, claimable, err := staker.GetClaimableRewardByAddress(self)
	if err != nil {
		panic(err.Error())
	}
	for _, tok := range tokens {
		if claimable[tok] <= 0 {
			continue
		}
		before := balanceOf(tok, self)
		staker.CollectProtocolFeeReward(cross(cur), tok)
		got := balanceOf(tok, self) - before
		if got > 0 {
			if err := pool.AddYield(tok, got); err != nil {
				panic(err.Error())
			}
			chain.Emit("Harvested", "token", tok, "amount", i64(got))
			logEvent("Harvested", "", 0, got, tok, "")
		}
	}
	harvest++
}

// validateOrder panics unless the order fields are acceptable.
func validateOrder(caller, payee address, token string, kind int, amount, periodSecs int64, funding int, capCap int64) {
	if !supported(token) || amount <= 0 || periodSecs <= 0 {
		panic("bad order")
	}
	if payee != caller && !payees.IsAccepted(caller, payee) {
		panic("payee has not accepted")
	}
	if kind == KindPercent && amount > 10000 {
		panic("percent above 100%")
	}
	if hearthacct.Funding(funding) == hearthacct.YieldThenCapital {
		if token != GNS || capCap <= 0 {
			panic("capital funding needs GNS and a cap")
		}
	}
}

// AddOrder creates a standing order for the caller. Percent orders take a
// share (in basis points) of newly earned yield in `token`.
func AddOrder(cur realm, payee address, token string, kind int, amount, periodSecs int64, funding int, capCap, reserveFloor int64) int {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	if len(a.Orders) >= MaxOrders {
		panic("too many orders")
	}
	validateOrder(caller, payee, token, kind, amount, periodSecs, funding, capCap)
	id := a.NextID
	a.NextID++
	a.Orders = append(a.Orders, &Order{
		ID: id, Payee: payee, Token: token, Kind: kind, Amount: amount,
		PeriodSecs: periodSecs, NextDue: time.Now().Unix() + periodSecs,
		Funding: funding, CapCap: capCap, ReserveFloor: reserveFloor,
		SeenEarned: a.Earned[token],
	})
	chain.Emit("OrderAdded", "owner", caller.String(), "id", strconv.Itoa(id), "payee", payee.String())
	logEvent("Order added", caller, id, amount, token, payee.String())
	return id
}

func findOrder(a *Account, id int) *Order {
	for _, o := range a.Orders {
		if o.ID == id && o.State != StateCancelled {
			return o
		}
	}
	panic("no such order")
}

// EditOrder changes one of the caller's orders. Payments already made stay
// counted. Arrears are cleared if the payee, token or kind changed, because the
// old debt was for a different payment.
func EditOrder(cur realm, id int, payee address, token string, kind int, amount, periodSecs int64, funding int, capCap, reserveFloor int64) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	o := findOrder(a, id)
	validateOrder(caller, payee, token, kind, amount, periodSecs, funding, capCap)
	if o.Payee != payee || o.Token != token || o.Kind != kind {
		o.Arrears = 0
		o.SeenEarned = a.Earned[token]
	}
	o.Payee, o.Token, o.Kind, o.Amount = payee, token, kind, amount
	o.Funding, o.CapCap, o.ReserveFloor = funding, capCap, reserveFloor
	if o.PeriodSecs != periodSecs {
		o.PeriodSecs = periodSecs
		if next := time.Now().Unix() + periodSecs; next < o.NextDue {
			o.NextDue = next
		}
	}
	chain.Emit("OrderEdited", "owner", caller.String(), "id", strconv.Itoa(id))
	logEvent("Order edited", caller, id, amount, token, payee.String())
}

// PauseOrder stops an order from being paid until it is resumed.
func PauseOrder(cur realm, id int) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	o := findOrder(a, id)
	if o.State != StateActive {
		panic("order is not active")
	}
	o.State, o.PausedBy = StatePaused, "owner"
	chain.Emit("OrderPaused", "owner", caller.String(), "id", strconv.Itoa(id))
	logEvent("Order paused", caller, id, 0, o.Token, "")
}

// ResumeOrder restarts a paused order (including one a safety rule paused).
// It will not pay for periods that passed while it was paused.
func ResumeOrder(cur realm, id int) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	o := findOrder(a, id)
	if o.State != StatePaused {
		panic("order is not paused")
	}
	o.State, o.PausedBy = StateActive, ""
	if now := time.Now().Unix(); o.NextDue < now {
		o.NextDue = now + o.PeriodSecs
	}
	o.SeenEarned = a.Earned[o.Token]
	chain.Emit("OrderResumed", "owner", caller.String(), "id", strconv.Itoa(id))
	logEvent("Order resumed", caller, id, 0, o.Token, "")
}

// CancelOrder ends one of the caller's orders.
func CancelOrder(cur realm, id int) {
	caller := cur.Previous().Address()
	a := account(caller)
	for _, o := range a.Orders {
		if o.ID == id {
			o.State = StateCancelled
			chain.Emit("OrderCancelled", "owner", caller.String(), "id", strconv.Itoa(id))
			logEvent("Order cancelled", caller, id, 0, o.Token, "")
			return
		}
	}
	panic("no such order")
}

// Tick settles an owner's yield and pays every order that is due. It is
// permissionless; a keeper normally calls it. It never pays from anything but
// yield unless the order explicitly allows capped capital.
func Tick(cur realm, owner address) {
	a, ok := accts[owner]
	if !ok {
		panic("unknown owner")
	}
	if a.Frozen {
		return
	}
	now := time.Now().Unix()
	if a.LastTick != 0 && now-a.LastTick < MinTickSecs {
		panic("ticked too recently")
	}
	a.LastTick = now
	lastRun = now
	settle(a)
	runGuard(cur, owner, a, now)

	for _, o := range a.Orders {
		if o.State != StateActive || !hearthacct.DueAt(o.NextDue, now) {
			continue
		}
		var base int64
		if o.Kind == KindFixed {
			base = o.Amount
		} else {
			fresh := a.Earned[o.Token] - o.SeenEarned
			p, err := hearthacct.PercentOfYield(fresh, o.Amount)
			if err != nil {
				panic(err.Error())
			}
			base = p
		}
		owed := base + o.Arrears
		funding := hearthacct.Funding(o.Funding)
		if o.Token != GNS {
			funding = hearthacct.YieldOnly
		}
		plan := hearthacct.PlanPayout(owed, a.Acc.Credited[o.Token], funding, o.CapCap, a.Acc.Reserve, o.ReserveFloor)

		if plan.FromYield > 0 {
			if err := a.Acc.Spend(o.Token, plan.FromYield); err != nil {
				panic(err.Error())
			}
			a.YieldSpent[o.Token] += plan.FromYield
		}
		if plan.FromCapital > 0 {
			a.Acc.Reserve -= plan.FromCapital
			a.CapitalUsed += plan.FromCapital
		}
		pay := plan.FromYield + plan.FromCapital
		if pay > 0 {
			send(cur, o.Token, o.Payee, pay)
		}
		o.Arrears = plan.Arrears
		o.Paid += pay
		o.SeenEarned = a.Earned[o.Token]
		o.NextDue = hearthacct.NextDue(o.NextDue, o.PeriodSecs, now)

		switch {
		case pay > 0 && plan.Arrears == 0:
			chain.Emit("OrderPaid", "owner", owner.String(), "id", strconv.Itoa(o.ID), "amount", i64(pay), "fromCapital", i64(plan.FromCapital))
			payments++
			logEvent("Paid", owner, o.ID, pay, o.Token, i64(plan.FromCapital))
		case pay > 0:
			chain.Emit("OrderPartial", "owner", owner.String(), "id", strconv.Itoa(o.ID), "paid", i64(pay), "owed", i64(plan.Arrears))
			payments++
			logEvent("Paid in part", owner, o.ID, pay, o.Token, i64(plan.FromCapital)+" "+i64(plan.Arrears))
		default:
			chain.Emit("OrderFailed", "owner", owner.String(), "id", strconv.Itoa(o.ID), "reason", plan.Reason)
			logEvent("Failed", owner, o.ID, 0, o.Token, clean(plan.Reason))
		}
	}
}

// SetMandate stores the caller's rulebook. A zero limit switches a rule off.
func SetMandate(cur realm, maxLockupSecs int64, exitOnLockup bool, stallWindowSecs int64, exitOnStall bool) {
	caller := cur.Previous().Address()
	if maxLockupSecs < 0 || stallWindowSecs < 0 {
		panic("negative limit")
	}
	a := account(caller)
	requireLive(a)
	a.Mandate = hearthrules.Mandate{
		MaxLockupSecs: maxLockupSecs, ExitOnLockup: exitOnLockup,
		StallWindowSecs: stallWindowSecs, ExitOnStall: exitOnStall,
	}
	chain.Emit("MandateChanged", "owner", caller.String())
	logEvent("Mandate saved", caller, 0, 0, "", "")
}

// Guard checks one owner's mandate against GnoSwap's live settings and acts
// only if a rule is broken, using only actions the mandate allows. It is
// permissionless: the caller cannot choose the action.
func Guard(cur realm, owner address) {
	a, ok := accts[owner]
	if !ok {
		panic("unknown owner")
	}
	runGuard(cur, owner, a, time.Now().Unix())
}

func runGuard(cur realm, owner address, a *Account, now int64) {
	verdicts := hguard.Check(a.Mandate, a.LastYieldAt, now)
	healthy := len(verdicts) == 0
	if healthy {
		a.DepositsPaused = false
		a.GuardTriggered = ""
	}
	for _, v := range verdicts {
		switch v.Action {
		case hearthrules.ActionPauseDeposits:
			if !a.DepositsPaused {
				a.DepositsPaused = true
				chain.Emit("DepositsPaused", "owner", owner.String(), "rule", v.Rule)
			}
		case hearthrules.ActionExit:
			startExit(cur, owner, a, v.Rule)
		default:
			if a.GuardTriggered != v.Rule {
				chain.Emit("GuardAlert", "owner", owner.String(), "rule", v.Rule, "reason", v.Reason)
			}
		}
		a.GuardTriggered = v.Rule
	}
}

// startExit unstakes all of an owner's earning principal and pauses their
// orders from using it. Only called when the mandate allows it.
func startExit(cur realm, owner address, a *Account, rule string) {
	staked := a.Acc.Staked
	if staked <= 0 {
		return
	}
	if err := pool.Unstake(a.Acc, staked); err != nil {
		panic(err.Error())
	}
	staker.Undelegate(cross(cur), cur.Address(), staked)
	a.Exiting += staked
	a.ExitReadyAt = time.Now().Unix() + staker.GetUnDelegationLockupPeriod()
	for _, o := range a.Orders {
		if o.State == StateActive {
			o.State, o.PausedBy = StatePaused, "guard"
		}
	}
	chain.Emit("GuardTriggered", "owner", owner.String(), "rule", rule, "action", "exit", "amount", i64(staked))
	logEvent("Guard triggered", owner, 0, staked, GNS, rule)
}

// SetBreakGlass stores the SHA-256 (lowercase hex) of a secret only the owner
// knows. Keep the secret OFF the wallet that holds this account, for example
// on paper. Set it up before you need it.
func SetBreakGlass(cur realm, secretHash string) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	if len(secretHash) != 64 {
		panic("secretHash must be 64 hex characters")
	}
	a.BreakGlassHash = secretHash
	chain.Emit("BreakGlassSet", "owner", caller.String())
}

// PanicCommit records a commitment h = sha256(secret|destination|nonce). Any
// address may send it, so the owner can use a fresh safe wallet. Commits are
// keyed by (owner, sender): a thief holding the owner's key cannot overwrite
// a commit made from another wallet.
func PanicCommit(cur realm, owner address, h string) {
	sender := cur.Previous().Address()
	if _, ok := accts[owner]; !ok {
		panic("unknown owner")
	}
	if len(h) != 64 {
		panic("h must be 64 hex characters")
	}
	commits[owner.String()+"/"+sender.String()] = &Commit{Hash: h, At: time.Now().Unix()}
	chain.Emit("PanicCommitted", "owner", owner.String(), "sender", sender.String())
}

// PanicReveal proves knowledge of the secret and fixes the destination. It
// freezes the account, cancels its orders, sends the liquid reserve and any
// credited yield to `dest` at once, and starts unstaking the principal, which
// ClaimBreakGlass later pays to `dest` and nowhere else.
func PanicReveal(cur realm, owner address, secret string, dest address, nonce string) {
	sender := cur.Previous().Address()
	a, ok := accts[owner]
	if !ok {
		panic("unknown owner")
	}
	requireLive(a)
	if a.BreakGlassHash == "" || hashHex(secret) != a.BreakGlassHash {
		panic("wrong secret")
	}
	k := owner.String() + "/" + sender.String()
	c, ok := commits[k]
	if !ok {
		panic("no commit from this sender")
	}
	now := time.Now().Unix()
	if now-c.At < MinRevealDelay {
		panic("reveal too soon after commit")
	}
	if hashHex(secret+"|"+dest.String()+"|"+nonce) != c.Hash {
		panic("commit does not match this secret, destination and nonce")
	}
	delete(commits, k)

	a.Frozen = true
	a.ExitToReserve = 0
	a.BreakDest = dest
	for _, o := range a.Orders {
		o.State = StateCancelled
	}
	// settle first so earned yield is included, then pay out what is liquid
	settle(a)
	if a.Acc.Reserve > 0 {
		amt := a.Acc.Reserve
		a.Acc.Reserve = 0
		gns.Transfer(cross(cur), dest, amt)
	}
	for _, tok := range tokens {
		if amt := a.Acc.Credited[tok]; amt > 0 {
			if err := a.Acc.Spend(tok, amt); err != nil {
				panic(err.Error())
			}
			a.YieldSpent[tok] += amt
			send(cur, tok, dest, amt)
		}
	}
	if staked := a.Acc.Staked; staked > 0 {
		if err := pool.Unstake(a.Acc, staked); err != nil {
			panic(err.Error())
		}
		staker.Undelegate(cross(cur), cur.Address(), staked)
		a.Exiting += staked
		a.ExitReadyAt = now + staker.GetUnDelegationLockupPeriod()
	}
	chain.Emit("BreakGlass", "owner", owner.String(), "destination", dest.String(), "exiting", i64(a.Exiting))
}

// ClaimBreakGlass pays a frozen account's unstaked principal to the destination
// fixed at reveal, once GnoSwap's lockup has passed. Anyone may call it.
func ClaimBreakGlass(cur realm, owner address) {
	a, ok := accts[owner]
	if !ok || !a.Frozen || a.Exiting <= 0 {
		panic("nothing to claim")
	}
	if time.Now().Unix() < a.ExitReadyAt {
		panic("lockup has not finished")
	}
	if readyGNS < a.Exiting {
		readyGNS += staker.CollectUndelegatedGns(cross(cur))
	}
	if readyGNS < a.Exiting {
		panic("GnoSwap has not released the GNS yet")
	}
	amt := a.Exiting
	a.Exiting = 0
	readyGNS -= amt
	gns.Transfer(cross(cur), a.BreakDest, amt)
	chain.Emit("BreakGlassClaimed", "owner", owner.String(), "destination", a.BreakDest.String(), "amount", i64(amt))
}

// ClaimWithdraw pays the caller their exiting GNS once GnoSwap's lockup has
// passed.
func ClaimWithdraw(cur realm) {
	caller := cur.Previous().Address()
	a, ok := accts[caller]
	if !ok || a.Exiting <= 0 {
		panic("nothing to claim")
	}
	requireLive(a)
	if time.Now().Unix() < a.ExitReadyAt {
		panic("lockup has not finished")
	}
	if readyGNS < a.Exiting {
		got := staker.CollectUndelegatedGns(cross(cur))
		readyGNS += got
	}
	if readyGNS < a.Exiting {
		panic("GnoSwap has not released the GNS yet")
	}
	amt := a.Exiting
	toReserve := a.ExitToReserve
	a.Exiting = 0
	a.ExitToReserve = 0
	readyGNS -= amt
	a.Acc.Reserve += toReserve
	if amt-toReserve > 0 {
		gns.Transfer(cross(cur), caller, amt-toReserve)
	}
	chain.Emit("WithdrawClaimed", "owner", caller.String(), "amount", i64(amt-toReserve), "toReserve", i64(toReserve))
	logEvent("Withdraw claimed", caller, 0, amt-toReserve, GNS, i64(toReserve))
}

// ReserveWithdraw returns liquid reserve GNS to the caller at once (it was
// never staked, so there is no lockup).
func ReserveWithdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	a, ok := accts[caller]
	if !ok || amount <= 0 || amount > a.Acc.Reserve {
		panic("bad amount")
	}
	requireLive(a)
	a.Acc.Reserve -= amount
	gns.Transfer(cross(cur), caller, amount)
	chain.Emit("ReserveWithdrawn", "owner", caller.String(), "amount", i64(amount))
	logEvent("Reserve withdrawn", caller, 0, amount, GNS, "")
}

// Audit recomputes the vault's invariants from its own state and the token
// balances. Anyone can call it. It never changes anything.
func Audit() (bool, string) { return audit(VaultAddr) }

func audit(self address) (bool, string) {
	ok := true
	report := ""
	fail := func(msg string) { ok = false; report += "FAIL: " + msg + "\n" }

	var staked int64
	for _, w := range owners {
		staked += accts[w].Acc.Staked
	}
	if staked != pool.TotalStaked {
		fail("sum of owner stakes does not equal total staked")
	} else {
		report += "ok: owner stakes add up to total staked\n"
	}

	for _, tok := range tokens {
		var credited, spent int64
		for _, w := range owners {
			credited += accts[w].Acc.Credited[tok]
			spent += accts[w].YieldSpent[tok]
		}
		if credited+spent+pool.Unallocated[tok] > pool.TotalYield[tok] {
			fail("yield credited plus spent exceeds yield received in " + tok)
		} else {
			report += "ok: no one is credited more yield than was received in " + tok + "\n"
		}
		owed := credited + pool.Unallocated[tok]
		if tok == GNS {
			var reserve int64
			for _, w := range owners {
				reserve += accts[w].Acc.Reserve
			}
			owed += reserve + readyGNS
		}
		if balanceOf(tok, self) < owed {
			fail("vault balance of " + tok + " is below what it owes")
		} else {
			report += "ok: vault holds enough " + tok + " to cover what it owes\n"
		}
	}
	return ok, report
}

// Owners returns every depositor address, comma-separated, so a keeper knows
// whom to tick.
func Owners() string {
	out := ""
	for i, w := range owners {
		if i > 0 {
			out += ","
		}
		out += w.String()
	}
	return out
}

// Position is a compact, read-only summary of one owner for apps and bots.
// Records are separated by ";" and fields by "|":
//
//	A|staked|reserve|exiting|exitReadyAt|frozen|capitalUsed|exitToReserve|depositsPaused|guardRule|lastYieldAt|lastTick|maxLockupSecs|exitOnLockup|stallSecs|exitOnStall
//	Y|token|available|spent|earned
//	O|id|payee|token|kind|amount|periodSecs|nextDue|state|arrears|paid|funding|capCap|reserveFloor|pausedBy
//
// Yield shown is what was settled at the last Harvest/Tick. "none" means the
// address has no account.
func Position(owner string) string {
	a, ok := accts[address(owner)]
	if !ok {
		return "none"
	}
	b := func(v bool) string {
		if v {
			return "1"
		}
		return "0"
	}
	m := a.Mandate
	out := "A|" + i64(a.Acc.Staked) + "|" + i64(a.Acc.Reserve) + "|" + i64(a.Exiting) + "|" + i64(a.ExitReadyAt) + "|" + b(a.Frozen) +
		"|" + i64(a.CapitalUsed) + "|" + i64(a.ExitToReserve) + "|" + b(a.DepositsPaused) + "|" + clean(a.GuardTriggered) +
		"|" + i64(a.LastYieldAt) + "|" + i64(a.LastTick) + "|" + i64(m.MaxLockupSecs) + "|" + b(m.ExitOnLockup) +
		"|" + i64(m.StallWindowSecs) + "|" + b(m.ExitOnStall)
	for _, tok := range tokens {
		out += ";Y|" + tok + "|" + i64(a.Acc.Credited[tok]) + "|" + i64(a.YieldSpent[tok]) + "|" + i64(a.Earned[tok])
	}
	for _, o := range a.Orders {
		out += ";O|" + strconv.Itoa(o.ID) + "|" + o.Payee.String() + "|" + o.Token + "|" +
			strconv.Itoa(o.Kind) + "|" + i64(o.Amount) + "|" + i64(o.PeriodSecs) + "|" +
			i64(o.NextDue) + "|" + strconv.Itoa(o.State) + "|" + i64(o.Arrears) + "|" + i64(o.Paid) +
			"|" + strconv.Itoa(o.Funding) + "|" + i64(o.CapCap) + "|" + i64(o.ReserveFloor) + "|" + o.PausedBy
	}
	return out
}

// Info is a compact, read-only summary of the whole vault:
// totalStaked|accounts|harvests|payments|lastTick|lockupSecs|withdrawalsHalted|auditOK
func Info() string {
	lockup, halted := hguard.Snapshot()
	ok, _ := audit(VaultAddr)
	h, k := "0", "0"
	if halted {
		h = "1"
	}
	if ok {
		k = "1"
	}
	return i64(pool.TotalStaked) + "|" + strconv.Itoa(len(owners)) + "|" + i64(harvest) + "|" + i64(payments) + "|" +
		i64(lastRun) + "|" + i64(lockup) + "|" + h + "|" + k
}

// Feed returns up to `limit` recent activity entries, newest first, for one
// owner (plus vault-wide entries such as harvests). Pass "" for everything.
// Entries are separated by ";" and fields by "|": at|kind|owner|id|amount|token|extra.
func Feed(owner string, limit int) string {
	if limit <= 0 || limit > MaxLog {
		limit = MaxLog
	}
	out := ""
	n := 0
	for i := len(logbuf) - 1; i >= 0 && n < limit; i-- {
		e := logbuf[i]
		if owner != "" && e.Owner != "" && e.Owner != address(owner) {
			continue
		}
		if n > 0 {
			out += ";"
		}
		out += i64(e.At) + "|" + clean(e.Kind) + "|" + e.Owner.String() + "|" + strconv.Itoa(e.ID) + "|" + i64(e.Amount) + "|" + e.Token + "|" + clean(e.Extra)
		n++
	}
	return out
}

// Stats is a small read-only summary for the status page.
func Stats() (totalStaked int64, accounts int, harvests int64) {
	return pool.TotalStaked, len(owners), harvest
}

// RequestWithdraw starts unstaking `amount` GNS. It stops earning at once and
// becomes claimable after GnoSwap's lockup. (Claiming is added next.)
func RequestWithdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	if err := pool.Unstake(a.Acc, amount); err != nil {
		panic(err.Error())
	}
	staker.Undelegate(cross(cur), cur.Address(), amount)
	a.Exiting += amount
	a.ExitReadyAt = time.Now().Unix() + staker.GetUnDelegationLockupPeriod()
	chain.Emit("WithdrawRequested", "owner", caller.String(), "amount", i64(amount))
	logEvent("Withdraw requested", caller, 0, amount, GNS, "")
}

// MoveToReserve unstakes `amount` and, once GnoSwap's lockup has passed and
// the caller claims, returns it to the caller's liquid reserve instead of the
// wallet. It stops earning at once. (GnoSwap's lockup means this is not instant.)
func MoveToReserve(cur realm, amount int64) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	if err := pool.Unstake(a.Acc, amount); err != nil {
		panic(err.Error())
	}
	staker.Undelegate(cross(cur), cur.Address(), amount)
	a.Exiting += amount
	a.ExitToReserve += amount
	a.ExitReadyAt = time.Now().Unix() + staker.GetUnDelegationLockupPeriod()
	chain.Emit("MovingToReserve", "owner", caller.String(), "amount", i64(amount))
	logEvent("Move to reserve started", caller, 0, amount, GNS, "")
}

// MoveFromReserve stakes `amount` of the caller's liquid reserve at once.
func MoveFromReserve(cur realm, amount int64) {
	caller := cur.Previous().Address()
	a := account(caller)
	requireLive(a)
	if a.DepositsPaused {
		panic("deposits are paused by a safety rule")
	}
	if amount <= 0 {
		panic("bad amount")
	}
	if err := pool.Stake(a.Acc, amount); err != nil {
		panic(err.Error())
	}
	gns.Approve(cross(cur), StakerAddr, amount)
	staker.Delegate(cross(cur), cur.Address(), amount, "")
	chain.Emit("MovedFromReserve", "owner", caller.String(), "amount", i64(amount))
	logEvent("Moved from reserve", caller, 0, amount, GNS, "")
}

// Render is the public dashboard.
func Render(path string) string {
	out := "# Hearth vault\n\n"
	out += "Testnet only. Total staked: " + i64(pool.TotalStaked) + " (6 decimals). Harvests run: " + strconv.Itoa(int(harvest)) + ".\n\n"
	for _, tok := range tokens {
		out += "- Yield received in " + tok + ": " + i64(pool.TotalYield[tok]) + "\n"
	}
	out += "\n## Accounts\n\n"
	if len(owners) == 0 {
		out += "No deposits yet.\n"
	}
	for _, w := range owners {
		a := accts[w]
		out += "### " + w.String() + "\n\n"
		out += "Staked " + i64(a.Acc.Staked) + ", reserve " + i64(a.Acc.Reserve) + ", capital used " + i64(a.CapitalUsed) + ", exiting " + i64(a.Exiting) + "\n\n"
		for _, o := range a.Orders {
			out += "- order " + strconv.Itoa(o.ID) + " to " + o.Payee.String() + " in " + o.Token + ", paid " + i64(o.Paid) + ", owed " + i64(o.Arrears) + ", state " + strconv.Itoa(o.State) + "\n"
		}
		out += "\n"
	}
	return out
}
