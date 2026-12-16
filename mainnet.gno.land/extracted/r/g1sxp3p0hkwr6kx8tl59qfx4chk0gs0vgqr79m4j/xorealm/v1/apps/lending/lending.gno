// Package lending is a demo lending pool built on the XORealm guard v2
// library (p/xorealm/guard). Suppliers lend ugnot; borrowers post a demo
// collateral token (XDEMO, from a faucet, priced by the council) and borrow
// ugnot against it.
//
// Every borrow goes through three layers, and each one can only make the
// answer stricter:
//
//  1. the lending preset: per-borrow cap, liquidity, utilisation, and a
//     breaker on borrow outflow per hour, on the collateral price move,
//     and on utilisation after withdrawals;
//  2. the model hook (guard.Gate): an optional hub model, switched in only
//     through a timelock (guard.Switch), may hold or block, never permit;
//  3. the hold queue: REVIEW borrows wait for the council.
//
// Repay and supplier withdrawals are never blocked by the breaker. Every
// borrow leaves a receipt that says which layer decided and why.
//
// Demo scope: XDEMO has no value, its price is set by the council (a
// simulated oracle), and there is no liquidation. Because the collateral is
// free, only the council supplies: no outside account can put ugnot at risk.
package lending

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/guard"
	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/hub"
)

// Council may supply, set the price, resume the breaker, decide held borrows
// and propose a model switch.
const Council = address("g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j")

const (
	gnot = int64(1_000_000)

	MaxBorrow      = 20 * gnot // per borrow
	MaxOutPerHour  = 50 * gnot // borrow outflow per window
	Window         = int64(3600)
	Step           = int64(300)       // 12 buckets
	ReviewUtilBps  = 8000             // over 80% utilisation after the borrow: held
	MaxUtilBps     = 9000             // over 90%: refused; Observe trips the breaker
	MaxMoveBps     = 2000             // a 20% collateral price move in the window trips it
	LTVBps         = 5000             // borrow up to 50% of the collateral value
	FaucetPerAddr  = int64(1_000_000) // XDEMO units one address may claim
	PriceScale     = int64(1_000)     // price = ugnot per 1000 XDEMO units
	InitialPrice   = 100 * gnot       // 0.1 GNOT per XDEMO unit
	ReviewTTL      = int64(86400)
	MaxHolds       = 16
	SwitchDelay    = int64(100) // blocks
	MaxReceipts    = 64
	MaxSupplyTotal = 1_000_000 * gnot
)

type account struct {
	supplied   int64 // ugnot lent to the pool
	faucet     int64 // XDEMO claimed and not posted
	claimed    int64 // XDEMO ever claimed
	collateral int64 // XDEMO posted
	debt       int64 // ugnot owed
}

type receipt struct {
	no         int
	height     int64
	time       int64
	who        address
	amount     int64
	rule       int
	ruleWhy    string
	modelID    int
	feat       string
	scores     []int
	modelV     int
	final      int
	outcome    string
	paused     bool
	pauseWhy   string
	windowOut  int64
	utilBefore int64 // bps
}

var (
	accounts avl.Tree // address -> *account
	supplied int64    // total ugnot supplied
	borrowed int64    // total ugnot owed by borrowers
	price    = InitialPrice

	breaker = guard.NewBreaker(Window, Step, MaxOutPerHour, MaxMoveBps)
	lend    = guard.NewLending(breaker, MaxBorrow, ReviewUtilBps, MaxUtilBps)
	holds   = guard.NewHoldQueue(ReviewTTL, MaxHolds)
	sw      *guard.Switch

	receipts []*receipt
	nReceipt int
	busy     bool
	selfPath string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	sw = guard.NewSwitch(guard.ModelRef{}, SwitchDelay)
	breaker.Price(price, now())
}

func now() int64    { return time.Now().Unix() }
func height() int64 { return runtime.ChainHeight() }

func acct(a address) *account {
	if v := accounts.Get(a.String()); v != nil {
		return v.(*account)
	}
	x := &account{}
	accounts.Set(a.String(), x)
	return x
}

// peek reads an account without creating it (for read-only calls).
func peek(a address) *account {
	if v := accounts.Get(a.String()); v != nil {
		return v.(*account)
	}
	return &account{}
}

func onlyCouncil(cur realm) {
	if cur.Previous().Address() != Council {
		panic("lending: council only")
	}
}

func userCall(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("lending: must be a direct user call")
	}
	return cur.Previous().Address()
}

func sentUgnot() int64 {
	s := unsafe.OriginSend()
	if len(s) != 1 || s[0].Denom != "ugnot" || s[0].Amount <= 0 {
		panic("lending: send ugnot only")
	}
	return s[0].Amount
}

func send(cur realm, to address, amount int64) {
	if busy {
		panic("lending: busy")
	}
	busy = true
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	busy = false
}

func utilBps() int64 {
	if supplied == 0 {
		return 0
	}
	return borrowed * 10000 / supplied
}

// ---- suppliers ----

// Supply lends the ugnot sent with the call to the pool. Council only (demo
// scope: the collateral is free, so outside supply would be unbacked).
// Panics: "lending: must be a direct user call", "lending: council only",
// "lending: send ugnot only", "lending: pool limit".
func Supply(cur realm) {
	who := userCall(cur)
	onlyCouncil(cur)
	amt := sentUgnot()
	if amt > MaxSupplyTotal-supplied {
		panic("lending: pool limit")
	}
	acct(who).supplied += amt
	supplied += amt
	chain.Emit("Supply", "who", who.String(), "amount", strconv.FormatInt(amt, 10))
}

// Withdraw takes back supplied ugnot from the cash in the pool. It is never
// blocked by the breaker; afterwards the utilisation breaker is checked.
func Withdraw(cur realm, amount int64) {
	noFunds(cur)
	who := userCall(cur)
	a := acct(who)
	if amount <= 0 || amount > a.supplied {
		panic("lending: bad amount")
	}
	if amount > supplied-borrowed-holds.LiveSum(now()) {
		panic("lending: not enough cash")
	}
	a.supplied -= amount
	supplied -= amount
	why := lend.Observe(borrowed, supplied, now())
	send(cur, who, amount)
	chain.Emit("Withdraw", "who", who.String(), "amount", strconv.FormatInt(amount, 10), "breaker", why)
}

// ---- collateral (demo token) ----

// Faucet credits XDEMO units to the caller, up to FaucetPerAddr in total.
func Faucet(cur realm, units int64) {
	noFunds(cur)
	a := acct(userCall(cur))
	if units <= 0 || units > FaucetPerAddr-a.claimed {
		panic("lending: faucet limit")
	}
	a.claimed += units
	a.faucet += units
}

// PostCollateral moves claimed XDEMO into collateral.
func PostCollateral(cur realm, units int64) {
	noFunds(cur)
	a := acct(userCall(cur))
	if units <= 0 || units > a.faucet {
		panic("lending: bad units")
	}
	a.faucet -= units
	a.collateral += units
}

func capacity(a *account) int64 {
	// collateral value in ugnot (units <= 1e6, price <= guard.MaxPrice = 2^42:
	// the product stays under 2^62), then the LTV share without overflow
	v := a.collateral * price / PriceScale
	return v/10000*LTVBps + v%10000*LTVBps/10000
}

// ---- price (simulated oracle) ----

// SetPrice sets the XDEMO price (ugnot per PriceScale units). Council only.
// A move over MaxMoveBps within the window trips the breaker.
func SetPrice(cur realm, p int64) {
	noFunds(cur)
	onlyCouncil(cur)
	setPrice(p)
}

func setPrice(p int64) {
	if p <= 0 || p > guard.MaxPrice {
		panic("lending: bad price")
	}
	// the last price still holds until now: feeding it again keeps a jump
	// measurable even when no update came within the window
	t := now()
	breaker.Price(price, t)
	price = p
	why := breaker.Price(p, t)
	chain.Emit("Price", "price", strconv.FormatInt(p, 10), "breaker", why)
}

// SimCrash drops the price by bps basis points: a demo of an oracle crash.
func SimCrash(cur realm, bps int64) {
	noFunds(cur)
	onlyCouncil(cur)
	if bps <= 0 || bps >= 10000 {
		panic("lending: bad crash")
	}
	setPrice(price * (10000 - bps) / 10000)
}

// Resume lifts a breaker pause. Council only.
func Resume(cur realm) {
	noFunds(cur)
	onlyCouncil(cur)
	breaker.Resume(now())
	breaker.Price(price, now())
	chain.Emit("Resume")
}

// ---- model (timelocked) ----

// ProposeModel schedules hub model id (8-byte input, 3 scores) to become the
// guard model after SwitchDelay blocks; id 0 schedules removing the model.
func ProposeModel(cur realm, id int) {
	noFunds(cur)
	onlyCouncil(cur)
	ref := guard.ModelRef{}
	if id != 0 {
		if hub.InBytes(id) != 8 {
			panic("lending: model needs 8 input bytes")
		}
		if s, _ := hub.EvalBytes(id, string(make([]byte, 8))); len(s) != 3 {
			panic("lending: model needs 3 scores")
		}
		ref = guard.ModelRef{ID: id, SHA: hub.Sha256(id)}
	}
	applied(sw.Apply(height())) // a due switch takes effect (and is announced) first
	sw.Propose(ref, height())
	chain.Emit("ModelSwitchProposed", "id", strconv.Itoa(ref.ID), "sha256", ref.SHA,
		"activate_at", strconv.FormatInt(sw.ActivateAt, 10))
}

// applied announces a switch that Apply just made live. This realm emits the
// switch events (not the guard package), so they carry this realm's path.
func applied(did bool) {
	if did {
		chain.Emit("ModelSwitched", "id", strconv.Itoa(sw.Live.ID), "sha256", sw.Live.SHA,
			"height", strconv.FormatInt(height(), 10))
	}
}

// CancelModel drops a pending model switch. Council only.
func CancelModel(cur realm) {
	noFunds(cur)
	onlyCouncil(cur)
	applied(sw.Apply(height()))
	p := sw.Pending
	sw.Cancel(height())
	chain.Emit("ModelSwitchCancelled", "id", strconv.Itoa(p.ID), "sha256", p.SHA)
}

func modelFn(id int) guard.Model {
	if id == 0 {
		return nil
	}
	return func(f string) []int {
		s, _ := hub.EvalBytes(id, f)
		return s
	}
}

func pct(a, b int64) byte {
	if b <= 0 {
		return 0
	}
	if a/b >= 3 { // over 255%: saturate before a*100 can overflow
		return 255
	}
	v := a * 100 / b
	if v > 255 {
		v = 255
	}
	if v < 0 {
		v = 0
	}
	return byte(v)
}

// features: utilisation after the borrow, amount vs the per-borrow cap,
// window outflow vs its limit, debt after vs capacity (all in %), and
// whether the account already has a held borrow. Bytes 5..7 are 0.
func features(who address, a *account, amount, t int64) string {
	f := make([]byte, 8)
	f[0] = pct(borrowed+amount, supplied)
	f[1] = pct(amount, MaxBorrow)
	f[2] = pct(breaker.WindowOut(t), MaxOutPerHour)
	f[3] = pct(a.debt+amount, capacity(a))
	for _, hd := range holds.Items {
		if hd.To == who.String() && holds.Live(hd, t) {
			f[4] = 1
		}
	}
	return string(f)
}

// ---- borrowing ----

// Borrow asks to borrow amount ugnot. It panics on input errors and when the
// collateral does not cover the borrow; otherwise it always leaves a
// receipt and returns its number with the final verdict (ALLOW: paid,
// REVIEW: held for the council, BLOCK: refused).
func Borrow(cur realm, amount int64) (int, string) {
	noFunds(cur)
	who := userCall(cur)
	t, h := now(), height()
	a := acct(who)
	if amount <= 0 {
		panic("lending: bad amount")
	}
	if amount > capacity(a)-a.debt {
		panic("lending: not enough collateral")
	}
	applied(sw.Apply(h))
	r := &receipt{height: h, time: t, who: who, amount: amount, utilBefore: utilBps()}
	r.rule, r.ruleWhy = lend.Borrow(amount, borrowed, supplied-holds.LiveSum(t), t)
	r.modelID = sw.Current(h).ID
	r.feat = features(who, a, amount, t)
	r.scores, r.modelV, r.final = guard.Gate(r.rule, modelFn(r.modelID), r.feat, nil)
	switch r.final {
	case guard.Allow:
		r.outcome = "paid"
		pay(cur, who, a, amount, t)
	case guard.Review:
		if holds.Full(t) {
			r.final, r.outcome = guard.Block, "refused: the review queue is full"
		} else {
			id, gone := holds.Add(who.String(), amount, int64(nReceipt+1), t)
			expire(gone)
			r.outcome = "held for review (hold " + strconv.FormatInt(id, 10) + ")"
		}
	default:
		r.outcome = "refused"
	}
	r.paused, r.pauseWhy, r.windowOut = breaker.Paused, breaker.Reason, breaker.WindowOut(t)
	n := addReceipt(r)
	chain.Emit("Borrow", "receipt", strconv.Itoa(n), "who", who.String(), "amount", strconv.FormatInt(amount, 10),
		"verdict", guard.VerdictName(r.final), "why", explain(r))
	return n, guard.VerdictName(r.final)
}

func pay(cur realm, who address, a *account, amount, t int64) {
	a.debt += amount
	borrowed += amount
	lend.CommitBorrow(amount, t)
	send(cur, who, amount)
}

func expire(gone []guard.Hold) {
	for _, g := range gone {
		if r := receiptNo(int(g.Ref)); r != nil {
			r.outcome = "expired without council approval"
		}
	}
}

// Approve pays a held borrow after re-checking the collateral and the
// lending rules at the current state. Council only.
//
// A hold that has expired returns "expired" (its receipt is marked, and the
// call succeeds so the mark is kept). Panics: "lending: council only",
// "hold: not found".
func Approve(cur realm, holdID int64) string {
	noFunds(cur)
	onlyCouncil(cur)
	t := now()
	gone := holds.Sweep(t)
	expire(gone)
	for _, g := range gone {
		if g.ID == holdID {
			return "expired"
		}
	}
	hd := holds.Take(holdID, t)
	who := address(hd.To)
	a := acct(who)
	r := receiptNo(int(hd.Ref))
	if hd.Amount > capacity(a)-a.debt {
		setOutcome(r, "refused at approval: not enough collateral")
		return "refused"
	}
	if v, why := lend.Borrow(hd.Amount, borrowed, supplied-holds.LiveSum(t), t); v == guard.Block {
		setOutcome(r, "refused at approval: "+why)
		return "refused"
	}
	setOutcome(r, "approved and paid")
	pay(cur, who, a, hd.Amount, t)
	return "paid"
}

// CancelHold refuses a held borrow. Council only. Expired holds are swept
// first, so an expired hold keeps its "expired" outcome and the call is a
// no-op for it. Panics: "lending: council only", "hold: not found".
func CancelHold(cur realm, holdID int64) {
	noFunds(cur)
	onlyCouncil(cur)
	gone := holds.Sweep(now())
	expire(gone)
	for _, g := range gone {
		if g.ID == holdID {
			return
		}
	}
	hd := holds.Cancel(holdID)
	setOutcome(receiptNo(int(hd.Ref)), "cancelled by the council")
}

func setOutcome(r *receipt, s string) {
	if r != nil {
		r.outcome = s
	}
}

// Repay pays back debt with the ugnot sent. Never blocked.
func Repay(cur realm) {
	who := userCall(cur)
	amt := sentUgnot()
	a := acct(who)
	if amt > a.debt {
		panic("lending: more than the debt")
	}
	a.debt -= amt
	borrowed -= amt
	chain.Emit("Repay", "who", who.String(), "amount", strconv.FormatInt(amt, 10))
}

// ---- receipts ----

func addReceipt(r *receipt) int {
	nReceipt++
	r.no = nReceipt
	if len(receipts) < MaxReceipts {
		receipts = append(receipts, r)
	} else {
		receipts[(nReceipt-1)%MaxReceipts] = r
	}
	return nReceipt
}

func receiptNo(n int) *receipt {
	if n < 1 || n > nReceipt || n <= nReceipt-MaxReceipts {
		return nil
	}
	return receipts[(n-1)%MaxReceipts]
}

// explain says which layer decided.
func explain(r *receipt) string {
	switch {
	case r.final == guard.Allow:
		return "within every limit"
	case r.rule != guard.Allow && r.ruleWhy == guard.BreakerPaused:
		return r.ruleWhy + " (" + r.pauseWhy + ")"
	case r.rule != guard.Allow:
		return r.ruleWhy
	case r.modelV == r.final:
		return "the guard model (hub model " + strconv.Itoa(r.modelID) + ") judged it " + guard.VerdictName(r.modelV)
	}
	return "malformed model output"
}

// Receipt returns receipt n: verdict, outcome, explanation and the model's
// scores. Panics: "lending: unknown receipt".
func Receipt(n int) (verdict, outcome, why string, modelID int, scores []int) {
	r := receiptNo(n)
	if r == nil {
		panic("lending: unknown receipt")
	}
	return guard.VerdictName(r.final), outcomeAt(r, now()), explain(r), r.modelID, append([]int(nil), r.scores...)
}

// outcomeAt is r's outcome as of t: a hold past its review window reads as
// expired even before a later call sweeps it from the queue.
func outcomeAt(r *receipt, t int64) string {
	if strings.HasPrefix(r.outcome, "held for review") && t-r.time >= ReviewTTL {
		return "expired without council approval"
	}
	return r.outcome
}

// Pool returns the pool state.
func Pool() (suppliedUgnot, borrowedUgnot, utilisationBps, priceNow int64, paused bool, pauseReason string) {
	return supplied, borrowed, utilBps(), price, breaker.Paused, breaker.Reason
}

// Account returns an account's position.
func Account(a address) (suppliedUgnot, collateralUnits, debtUgnot, capacityUgnot int64) {
	x := peek(a)
	return x.supplied, x.collateral, x.debt, capacity(x)
}

// noFunds refuses ugnot attached to a call that takes none. Coins sent with a
// direct user call land in this realm, and no balance would record them.
// Calls from other realms are not affected (their coins never reach here).
// Panics: "lending: this call takes no ugnot".
func noFunds(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("lending: this call takes no ugnot")
	}
}
