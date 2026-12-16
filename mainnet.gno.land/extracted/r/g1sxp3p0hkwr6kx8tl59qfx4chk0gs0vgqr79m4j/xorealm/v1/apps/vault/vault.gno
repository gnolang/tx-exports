// Package vault is an AI-triaged payment vault for agents.
//
// An owner funds a vault and names an agent that may propose payments. Hard
// limits bound what the agent can move: a per-payment cap, a rolling 24-hour
// cap, an absolute lifetime cap, a daily cap on payments to recipients the
// owner has not confirmed, a daily recipient count, and an agent lease that
// expires. Every proposal inside those limits is then triaged by an on-chain
// neural net (the wallet model on the XORealm Model Hub, pinned by SHA-256):
//
//	ALLOW  -> paid at once
//	REVIEW -> held until the owner approves or cancels it (or it expires)
//	BLOCK  -> refused; the agent gets a strike, and StrikeLimit strikes freeze the vault
//
// Each decision leaves a receipt: the 64 feature bits, the model scores, the
// verdict, the hub ID of the pinned model, and a counterfactual measured by re-running the
// model. Anyone can replay a receipt with a free vm/qeval query (Replay).
//
// The limits bound the loss if the agent key is lost; the model sorts the
// payments inside those limits and explains each decision. See
// docs/THREAT-MODEL.md.
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/guard"
	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/hub"
)

// WalletModelSha256 pins the wallet net (64-64-3) the vault runs.
const WalletModelSha256 = "a7019cd2970016d5cdf4bd6973f1f8adc7570bdb28ed331981b4c0891621ea8f"

// Policy and limits.
const (
	// AllowMargin: ALLOW needs score_ALLOW - max(score_REVIEW, score_BLOCK) >= AllowMargin
	// (chosen on validation data when the model was trained). For the pinned
	// wallet net that lead is always odd (score_i - score_j has the fixed
	// parity of popcount(w_i XOR w_j) + thr_j - thr_i), so a margin of 2
	// acts as 3.
	AllowMargin = guard.AllowMargin
	// NearBit is the feature bit set for a lookalike of a confirmed recipient.
	NearBit = guard.NearBit
	// StrikeLimit BLOCK verdicts freeze the vault.
	StrikeLimit = 2
	// ReviewTTL is how long a held payment waits for the owner, in seconds.
	ReviewTTL = 86400
	// MaxPaymentsPer24h bounds payments per rolling day, so the 64-entry
	// history always covers the whole 24-hour window.
	MaxPaymentsPer24h = guard.MaxPaymentsPer24h
	// MaxConfirmed is the size limit of a vault's confirmed recipient list.
	MaxConfirmed = guard.MaxConfirmed
	// MaxReceipts receipts are kept per vault; a new one replaces the oldest.
	MaxReceipts = 32
	// MinLease and MaxLease bound an agent lease, in seconds.
	MinLease = 3600
	MaxLease = 90 * 86400
)

// Verdicts.
const (
	Allow  = guard.Allow
	Review = guard.Review
	Block  = guard.Block
)

// Feature constants, from the guard.
const (
	HistCap   = guard.HistCap
	NFeatures = guard.NFeatures
	MaxAmount = guard.MaxAmount
	MaxWeek   = guard.MaxWeek
	NearPre   = guard.NearPre
	NearSuf   = guard.NearSuf
)

var verdictNames = []string{"ALLOW", "REVIEW", "BLOCK"}

type payment struct {
	to        address
	amount    int64
	created   int64 // unix seconds
	receiptNo int
}

type receipt struct {
	no         int
	time       int64
	height     int64
	to         address
	amount     int64
	feat       string // 8 raw bytes
	scores     []int
	verdict    int
	outcome    string // "paid", "held for review", "refused", "approved and paid", ...
	cf         string // counterfactual
	modelID    int
	confirmed  bool
	strikesNow int
}

type vault struct {
	id         int
	owner      address
	agent      address // empty when revoked
	leaseUntil int64

	*guard.State // limits, history, hour ring, confirmed recipients, owner time

	balance int64 // ugnot held for this vault

	pending  *payment
	receipts []*receipt // ring
	nReceipt int
	strikes  int
	frozen   bool
}

var (
	ids    seqid.ID
	vaults avl.Tree // key(id) -> *vault
	busy   bool     // re-entrancy latch around coin sends
)

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func now() int64 { return time.Now().Unix() }

// canon returns the lowercase spelling of an address. Bech32 also accepts the
// all-uppercase spelling of the same account; the vault compares addresses as
// strings, so it stores and compares one spelling only.
func canon(a address) address {
	if !a.IsValid() {
		return a // invalid stays invalid; callers reject it
	}
	return address(strings.ToLower(a.String()))
}

func heightNow() int64 { return runtime.ChainHeight() }

func get(id int) *vault {
	v := vaults.Get(key(id))
	if v == nil {
		panic("vault: unknown vault")
	}
	return v.(*vault)
}

// ownerOf returns vault id after checking that caller owns it; it records
// the owner's action time (a feature input).
// Panics: "vault: unknown vault", "vault: not the owner".
func ownerOf(id int, caller address) *vault {
	v := get(id)
	if v.owner != caller {
		panic("vault: not the owner")
	}
	v.OwnerT = now()
	return v
}

// heldNow reports whether a payment is held for review and not yet expired at t.
func (v *vault) heldNow(t int64) bool {
	return v.pending != nil && t-v.pending.created < ReviewTTL
}

func notBusy() {
	if busy {
		panic("vault: busy")
	}
}

// Create opens a vault owned by the caller (a direct user call) and returns
// its ID. Amounts are in ugnot.
//
//	agent            the address allowed to Propose payments
//	perTx            largest single payment
//	perDay           most paid in any rolling 24 hours (counted by the hour,
//	                 so the window covers the last 24 to 25 hours)
//	lifetime         most ever paid by this vault, across every agent
//	newPerDay        most paid per 24 hours to recipients the owner has not
//	                 confirmed (0: only confirmed recipients)
//	recipientsPerDay most distinct recipients per 24 hours
//	leaseSeconds     the agent may Propose for this long (MinLease..MaxLease)
//	weekRef          the owner's expected weekly spend (0: unset), a feature input
//
// Panics: "vault: create must be a direct user call", "vault: bad agent",
// "vault: caps must satisfy 0 < perTx <= perDay <= lifetime <= MaxAmount",
// "vault: newPerDay must be between 0 and perDay",
// "vault: recipientsPerDay must be between 1 and MaxPaymentsPer24h",
// "vault: bad lease", "vault: bad weekRef".
func Create(cur realm, agent address, perTx, perDay, lifetime, newPerDay int64, recipientsPerDay int, leaseSeconds int64, weekRef int64) int {
	noFunds(cur)
	if !cur.Previous().IsUserCall() {
		panic("vault: create must be a direct user call")
	}
	owner := cur.Previous().Address()
	if !agent.IsValid() || agent == owner {
		panic("vault: bad agent")
	}
	if !(0 < perTx && perTx <= perDay && perDay <= lifetime && lifetime <= MaxAmount) {
		panic("vault: caps must satisfy 0 < perTx <= perDay <= lifetime <= MaxAmount")
	}
	if newPerDay < 0 || newPerDay > perDay {
		panic("vault: newPerDay must be between 0 and perDay")
	}
	if recipientsPerDay < 1 || recipientsPerDay > MaxPaymentsPer24h {
		panic("vault: recipientsPerDay must be between 1 and MaxPaymentsPer24h")
	}
	if leaseSeconds < MinLease || leaseSeconds > MaxLease {
		panic("vault: bad lease")
	}
	if weekRef < 0 || weekRef > MaxWeek {
		panic("vault: bad weekRef")
	}
	id := int(ids.Next())
	t := now()
	vaults.Set(key(id), &vault{id: id, owner: owner, agent: agent, leaseUntil: t + leaseSeconds,
		State: guard.NewState(guard.Limits{PerTx: perTx, PerDay: perDay, Lifetime: lifetime, NewPerDay: newPerDay,
			RecipientsPerDay: recipientsPerDay, WeekRef: weekRef}, t),
		receipts: make([]*receipt, MaxReceipts)})
	chain.Emit("VaultCreated", "vault", strconv.Itoa(id), "owner", owner.String(), "agent", agent.String())
	return id
}

// Deposit adds the ugnot sent with this call to vault id. Only the owner
// deposits (so no one else can shift the balance the features read), by a
// direct user call that sends exactly one coin, ugnot, with a positive amount.
// Panics: "vault: deposit must be a direct user call", "vault: send ugnot only",
// "vault: unknown vault", "vault: not the owner", "vault: balance limit".
func Deposit(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("vault: deposit must be a direct user call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("vault: send ugnot only")
	}
	v := ownerOf(id, cur.Previous().Address())
	if sent[0].Amount > MaxAmount-v.balance { // no overflow: balance <= MaxAmount
		panic("vault: balance limit")
	}
	v.balance += sent[0].Amount
	chain.Emit("Deposit", "vault", strconv.Itoa(id), "amount", strconv.FormatInt(sent[0].Amount, 10))
}

// ConfirmRecipient adds to to the owner's confirmed list. Owner only.
// Panics: "vault: unknown vault", "vault: not the owner", "vault: bad address", "vault: too many confirmed recipients".
func ConfirmRecipient(cur realm, id int, to address) {
	noFunds(cur)
	to = canon(to)
	v := ownerOf(id, cur.Previous().Address())
	if !to.IsValid() {
		panic("vault: bad address")
	}
	if r := v.Confirm(to.String()); r != "" {
		panic("vault: " + r)
	}
}

// RemoveRecipient drops to from the confirmed list. Owner only.
// Panics: "vault: unknown vault", "vault: not the owner".
func RemoveRecipient(cur realm, id int, to address) {
	noFunds(cur)
	to = canon(to)
	v := ownerOf(id, cur.Previous().Address())
	v.Unconfirm(to.String())
}

// SetAgent names a new agent with a fresh lease and clears strikes. A payment
// held for review is cancelled (it came from the previous agent). Every cap,
// including the lifetime total already paid, carries over. Owner only.
// Panics: "vault: unknown vault", "vault: not the owner", "vault: bad agent",
// "vault: bad lease".
func SetAgent(cur realm, id int, agent address, leaseSeconds int64) {
	noFunds(cur)
	v := ownerOf(id, cur.Previous().Address())
	if !agent.IsValid() || agent == v.owner {
		panic("vault: bad agent")
	}
	if leaseSeconds < MinLease || leaseSeconds > MaxLease {
		panic("vault: bad lease")
	}
	v.agent, v.leaseUntil, v.strikes = agent, now()+leaseSeconds, 0
	v.dropHeld("cancelled: the agent was replaced")
}

// dropHeld cancels the held payment, if any, recording why on its receipt.
func (v *vault) dropHeld(why string) {
	if v.pending != nil {
		v.receipts[(v.pending.receiptNo-1)%MaxReceipts].outcome = why
		v.pending = nil
	}
}

// RevokeAgent removes the agent and cancels any payment held for review; no
// one can Propose until SetAgent. Owner only.
// Panics: "vault: unknown vault", "vault: not the owner".
func RevokeAgent(cur realm, id int) {
	noFunds(cur)
	v := ownerOf(id, cur.Previous().Address())
	v.agent = ""
	v.dropHeld("cancelled: the agent was revoked")
}

// Freeze stops all agent payments and owner approvals. Owner only.
func Freeze(cur realm, id int) {
	noFunds(cur)
	v := ownerOf(id, cur.Previous().Address())
	v.frozen = true
}

// Unfreeze reopens the vault and clears strikes. Owner only.
func Unfreeze(cur realm, id int) {
	noFunds(cur)
	v := ownerOf(id, cur.Previous().Address())
	v.frozen, v.strikes = false, 0
}

// Withdraw sends amount ugnot from the vault to the owner. Always available
// to the owner, frozen or not. Owner actions are direct calls (MsgCall):
// the owner is the caller's address. Panics: "vault: unknown vault", "vault: not the owner",
// "vault: bad amount", "vault: busy".
func Withdraw(cur realm, id int, amount int64) {
	noFunds(cur)
	notBusy()
	v := ownerOf(id, cur.Previous().Address())
	if amount <= 0 || amount > v.balance {
		panic("vault: bad amount")
	}
	v.balance -= amount
	send(cur, v.owner, amount)
	chain.Emit("Withdraw", "vault", strconv.Itoa(id), "amount", strconv.FormatInt(amount, 10))
}

// send moves ugnot from this realm to to, inside the re-entrancy latch.
func send(cur realm, to address, amount int64) {
	busy = true
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	busy = false
}

// ---- limits ----

// checkLimits panics with "vault: frozen" or the first hard limit (see
// guard.State.Check) a payment of amount to to would break at time t, as
// "vault: " + reason.
func (v *vault) checkLimits(to address, amount int64, t int64) {
	if v.frozen {
		panic("vault: frozen")
	}
	if r := v.Check(to.String(), amount, v.balance, t); r != "" {
		panic("vault: " + r)
	}
}

// pay records a payment in the vault state, then sends it (state first).
func (v *vault) pay(cur realm, to address, amount int64, t int64) {
	v.record(to, amount, t)
	send(cur, to, amount)
}

// record books a payment: the balance here, the rest in the guard state.
func (v *vault) record(to address, amount int64, t int64) {
	v.balance -= amount
	v.Record(to.String(), amount, t)
}

// featuresFor computes the 64 feature bits for paying amount to to at time t.
func (v *vault) featuresFor(to string, amount int64, t int64) string {
	return v.Features(to, amount, v.balance, t)
}

// ---- model + policy ----

func walletModel() int {
	id := hub.ByHash(WalletModelSha256)
	if id == 0 {
		panic("vault: wallet model not registered")
	}
	return id
}

// decide applies the guard policy (guard.Decide) to scores [ALLOW, REVIEW, BLOCK].
func decide(scores []int, feat string) int { return guard.Decide(scores, feat) }

// modelFn is the call-local guard.Model for hub model id.
func modelFn(id int) guard.Model {
	return func(f string) []int {
		s, _ := hub.EvalBytes(id, f)
		return s
	}
}

// A paid listing must not stall this realm (the hub lets the first uploader
// set a fee): with a fee, it falls back to the free read, which counts no use.
func useModel(cur realm, id int, feat string) []int {
	if hub.Fee(id) == 0 {
		s, _ := hub.Use(cross(cur), id, toHex(feat), 0)
		return s
	}
	s, _ := hub.EvalBytes(id, feat)
	return s
}

// judge evaluates the model and the policy on a feature string.
func judge(model int, feat string) ([]int, int) { return guard.Judge(modelFn(model), feat) }

// counterfactual: see guard.State.Counterfactual.
func (v *vault) counterfactual(model int, to address, amount int64, t int64) string {
	return v.Counterfactual(modelFn(model), to.String(), amount, v.balance, t)
}

func (v *vault) addReceipt(r *receipt) int {
	v.nReceipt++
	r.no = v.nReceipt
	v.receipts[(r.no-1)%MaxReceipts] = r
	return r.no
}

// ---- agent ----

// Propose asks vault id to pay amount ugnot to to. Only the vault's agent may
// call it, while its lease runs. The caller, the lease, any held payment and
// the address are checked, then every hard limit (see checkLimits; a broken
// limit reverts the call); then the wallet model
// triages the payment:
//
//	ALLOW  -> paid now
//	REVIEW -> held for the owner (one held payment at a time; it expires after ReviewTTL)
//	BLOCK  -> refused, one strike; StrikeLimit strikes freeze the vault
//
// It returns the verdict ("ALLOW", "REVIEW" or "BLOCK") and the receipt number.
// Panics: "vault: unknown vault", "vault: busy", "vault: not the agent",
// "vault: lease expired", "vault: a payment is already held for review",
// "vault: bad address" (invalid, or the vault realm itself),
// "vault: wallet model not registered", and the
// checkLimits messages.
func Propose(cur realm, id int, to address, amount int64) (string, int) {
	noFunds(cur)
	to = canon(to)
	notBusy()
	v := get(id)
	caller := cur.Previous().Address()
	if caller != v.agent { // a revoked agent is "", which no caller matches
		panic("vault: not the agent")
	}
	t := now()
	if t >= v.leaseUntil {
		panic("vault: lease expired")
	}
	if v.pending != nil {
		if t-v.pending.created < ReviewTTL {
			panic("vault: a payment is already held for review")
		}
		v.receipts[(v.pending.receiptNo-1)%MaxReceipts].outcome = "expired without owner approval"
		v.pending = nil
	}
	if !to.IsValid() || to == cur.Address() {
		panic("vault: bad address")
	}
	v.checkLimits(to, amount, t)
	model := walletModel()
	feat := v.featuresFor(to.String(), amount, t)
	scores := useModel(cur, model, feat)
	d := decide(scores, feat)
	r := &receipt{time: t, height: 0, to: to, amount: amount, feat: feat, scores: scores, verdict: d,
		modelID: model, confirmed: v.IsConfirmed(to.String())}
	r.height = heightNow()
	r.cf = v.counterfactual(model, to, amount, t)
	switch d {
	case Allow:
		r.outcome = "paid"
		n := v.addReceipt(r)
		v.pay(cur, to, amount, t)
		emitDecision(v, r)
		return verdictNames[d], n
	case Review:
		r.outcome = "held for review"
		n := v.addReceipt(r)
		v.pending = &payment{to: to, amount: amount, created: t, receiptNo: n}
		emitDecision(v, r)
		return verdictNames[d], n
	}
	v.strikes++
	r.outcome = "refused"
	if v.strikes >= StrikeLimit {
		v.frozen = true
		r.outcome = "refused; vault frozen"
	}
	r.strikesNow = v.strikes
	n := v.addReceipt(r)
	emitDecision(v, r)
	return verdictNames[d], n
}

func emitDecision(v *vault, r *receipt) {
	chain.Emit("Decision", "vault", strconv.Itoa(v.id), "receipt", strconv.Itoa(r.no),
		"verdict", verdictNames[r.verdict], "to", r.to.String(), "amount", strconv.FormatInt(r.amount, 10),
		"outcome", r.outcome)
}

// ---- owner review ----

// Approve pays the held payment after checking every hard limit again at the
// current time. receiptNo is the receipt of the payment the owner reviewed:
// if a different payment is held now, nothing is paid. Owner only.
// Panics: "vault: not the owner", "vault: busy", "vault: nothing held for review",
// "vault: a different payment is held", "vault: held payment expired", and the
// checkLimits messages.
func Approve(cur realm, id int, receiptNo int) {
	noFunds(cur)
	notBusy()
	v := ownerOf(id, cur.Previous().Address())
	p := v.pending
	if p == nil {
		panic("vault: nothing held for review")
	}
	if p.receiptNo != receiptNo {
		panic("vault: a different payment is held")
	}
	t := now()
	if t-p.created >= ReviewTTL {
		panic("vault: held payment expired")
	}
	v.checkLimits(p.to, p.amount, t)
	v.pending = nil
	v.receipts[(p.receiptNo-1)%MaxReceipts].outcome = "approved by the owner and paid"
	v.pay(cur, p.to, p.amount, t)
	chain.Emit("Approved", "vault", strconv.Itoa(id), "receipt", strconv.Itoa(p.receiptNo))
}

// Cancel drops the held payment with receipt receiptNo. Owner only.
// Panics: "vault: not the owner", "vault: nothing held for review",
// "vault: a different payment is held".
func Cancel(cur realm, id int, receiptNo int) {
	noFunds(cur)
	v := ownerOf(id, cur.Previous().Address())
	p := v.pending
	if p == nil {
		panic("vault: nothing held for review")
	}
	if p.receiptNo != receiptNo {
		panic("vault: a different payment is held")
	}
	v.pending = nil
	v.receipts[(p.receiptNo-1)%MaxReceipts].outcome = "cancelled by the owner"
	chain.Emit("Cancelled", "vault", strconv.Itoa(id), "receipt", strconv.Itoa(p.receiptNo))
}

// noFunds refuses ugnot attached to a call that takes none. Coins sent with a
// direct user call land in this realm, and no balance would record them.
// Calls from other realms are not affected (their coins never reach here).
// Panics: "vault: this call takes no ugnot".
func noFunds(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("vault: this call takes no ugnot")
	}
}
