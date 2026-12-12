// Package kitty is a shared pot that an AI agent can spend only by the rules.
//
// An owner creates a kitty, anyone can fund it, and one agent can pay out of
// it, but only to allowlisted addresses and within per-spend and per-window
// caps checked by gno.land/p/.../kittypolicy. A refused payout does not
// revert: it is written to the kitty's public ledger. The owner can pause the
// agent, fire it in one call, approve over-cap requests, or bind the agent to a
// single session key.
package kitty

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1rv2mlk002cpc87y8mx2x2zps75kf7p63vl8yn7/kittypolicy/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	denom         = "ugnot"
	maxLedger     = 100       // ledger rows kept on-chain per kitty
	maxPending    = 10        // open over-cap requests per kitty
	pendingBlocks = 24 * 1020 // a request expires after ~1 day (~3.5 s blocks)
	maxMemo       = 80
	statusActive  = "active"
	statusPaused  = "paused"
	statusFired   = "fired"
	reasonPaused  = "paused"
	reasonBalance = "insufficient_balance"
	reasonTooMany = "too_many_pending"
)

// Kitty is one purse with its rules, agent and ledger.
type Kitty struct {
	ID           string
	Owner        address
	Agent        address // empty when fired
	AgentSession address // optional: only this session key may spend
	Policy       kittypolicy.Policy
	Window       kittypolicy.Window
	Balance      int64 // ugnot available to spend
	Held         int64 // ugnot reserved by open requests
	Status       string
	Created      int64
	PaidOut      int64   // lifetime ugnot paid out
	Denials      int64   // lifetime refused payouts
	Seq          int64   // last ledger sequence number
	Ledger       []Entry // ring of the last maxLedger rows
	Head         int     // next slot to overwrite once the ring is full
	Pending      []*Pending
}

// Entry is one ledger row. Rows are stored by value in a fixed ring: this
// costs ~0.07 GNOT of storage per row instead of ~0.32 with an avl.Tree of
// pointers (measured on a v1.8 node), and nothing once the ring is full.
type Entry struct {
	Seq     int64
	Height  int64
	Kind    string // create, deposit, spend, denied, request, approved, rejected, expired, fire, hire, pause, resume, policy, withdraw
	By      address
	To      address
	Amount  int64
	Note    string
	Session address // session key that signed an agent action, if any
}

// Pending is an over-cap payout waiting for the owner.
type Pending struct {
	Seq       int64
	To        address
	Amount    int64
	Memo      string
	ExpiresAt int64
}

var (
	kitties = avl.NewTree() // padded id -> *Kitty
	nextID  int64
	// Running totals over all kitties, kept in step by the helpers at the
	// bottom of this file so pages never have to loop over every kitty.
	totalBalance, totalHeld, totalPaid, totalDenials int64
)

// ---- Owner: create and configure ------------------------------------------

// Create opens a kitty owned by the caller. allowlist is comma-separated.
// Amounts are ugnot, windowBlocks and expiry are block heights (expiry 0 = never).
func Create(cur realm, agent address, perSpend, windowCap, windowBlocks, expiry int64, allowlist string) string {
	mustBeCurrent(cur)
	owner := cur.Previous().Address()
	if !agent.IsValid() {
		panic("agent must be a valid address")
	}
	h := runtime.ChainHeight()
	p := kittypolicy.Policy{
		PerSpendCap:  perSpend,
		WindowCap:    windowCap,
		WindowBlocks: windowBlocks,
		ExpiryHeight: expiry,
		Allowlist:    kittypolicy.ParseAllowlist(allowlist),
	}
	if err := kittypolicy.Validate(p, h); err != nil {
		panic(err.Error())
	}
	nextID++
	id := strconv.FormatInt(nextID, 10)
	k := &Kitty{
		ID: id, Owner: owner, Agent: agent, Policy: p,
		Status: statusActive, Created: h,
	}
	kitties.Set(key(nextID), k)
	record(k, "create", owner, agent, 0, "agent hired")
	chain.Emit("KittyCreated", "id", id, "owner", owner.String(), "agent", agent.String())
	return id
}

// SetPolicy replaces the rules. The current window's spending carries over.
func SetPolicy(cur realm, id string, perSpend, windowCap, windowBlocks, expiry int64, allowlist string) {
	k := ownerKitty(cur, id)
	p := kittypolicy.Policy{
		PerSpendCap:  perSpend,
		WindowCap:    windowCap,
		WindowBlocks: windowBlocks,
		ExpiryHeight: expiry,
		Allowlist:    kittypolicy.ParseAllowlist(allowlist),
	}
	if err := kittypolicy.Validate(p, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
	k.Policy = p
	record(k, "policy", k.Owner, "", 0, "rules updated")
}

// SetAgent hires an agent (re-activating a fired kitty). session is optional:
// when set, only a transaction signed by that session key can spend.
func SetAgent(cur realm, id string, agent, session address) {
	k := ownerKitty(cur, id)
	if !agent.IsValid() {
		panic("agent must be a valid address")
	}
	if session != "" && !session.IsValid() {
		panic("session must be empty or a valid address")
	}
	k.Agent, k.AgentSession = agent, session
	if k.Status == statusFired {
		k.Status = statusActive
	}
	note := "agent hired"
	if session != "" {
		note += ", bound to session key " + session.String()
	}
	record(k, "hire", k.Owner, agent, 0, note)
}

// Fire removes the agent at once. Its next call is refused.
func Fire(cur realm, id string) {
	k := ownerKitty(cur, id)
	if k.Status == statusFired {
		panic("agent already fired")
	}
	fired := k.Agent
	k.Agent, k.AgentSession, k.Status = "", "", statusFired
	record(k, "fire", k.Owner, fired, 0, "agent fired")
	chain.Emit("KittyFired", "id", k.ID, "agent", fired.String())
}

// Pause freezes or resumes spending without firing the agent.
func Pause(cur realm, id string, paused bool) {
	k := ownerKitty(cur, id)
	if k.Status == statusFired {
		panic("hire an agent first")
	}
	if paused {
		k.Status = statusPaused
		record(k, "pause", k.Owner, "", 0, "spending paused")
		return
	}
	k.Status = statusActive
	record(k, "resume", k.Owner, "", 0, "spending resumed")
}

// Withdraw sends available funds back to the owner.
func Withdraw(cur realm, id string, amount int64) {
	k := ownerKitty(cur, id)
	if amount <= 0 || amount > k.Balance {
		panic("amount must be between 1 and the available balance")
	}
	addBalance(k, -amount)
	send(cur, k.Owner, amount)
	record(k, "withdraw", k.Owner, k.Owner, amount, "")
}

// ---- Anyone: fund ----------------------------------------------------------

// Deposit credits the ugnot sent with a direct user call to kitty id.
func Deposit(cur realm, id string) {
	runtime.AssertOriginCall()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("deposit must be a direct user call")
	}
	k := mustGet(id)
	amount := unsafe.OriginSend().AmountOf(denom)
	if amount <= 0 {
		panic("send ugnot with the call")
	}
	addBalance(k, amount)
	record(k, "deposit", prev.Address(), "", amount, "")
	chain.Emit("KittyDeposit", "id", id, "from", prev.Address().String(), "amount", itoa(amount))
}

// ---- Agent: spend ----------------------------------------------------------

// Spend pays `to` if the rules allow it. Otherwise nothing moves, the refusal
// is written to the ledger, and the reason code is returned (the tx succeeds,
// so the refusal stays on-chain).
func Spend(cur realm, id string, to address, amount int64, memo string) string {
	k, sess := agentKitty(cur, id)
	h := runtime.ChainHeight()
	expireRequests(k, h)
	k.Window = kittypolicy.Roll(k.Policy, k.Window, h)
	reason := kittypolicy.OK
	if k.Status == statusPaused {
		reason = reasonPaused
	}
	if reason == kittypolicy.OK {
		reason = kittypolicy.Check(k.Policy, k.Window, h, to.String(), amount)
	}
	if reason == kittypolicy.OK && amount > k.Balance {
		reason = reasonBalance
	}
	if reason != kittypolicy.OK {
		addDenial(k)
		recordAs(k, "denied", k.Agent, sess, to, amount, withMemo(reason, memo))
		chain.Emit("KittyDenied", "id", k.ID, "to", to.String(), "amount", itoa(amount), "reason", reason)
		return reason
	}
	addBalance(k, -amount)
	k.Window.Spent += amount
	addPaid(k, amount)
	send(cur, to, amount)
	recordAs(k, "spend", k.Agent, sess, to, amount, clean(memo))
	chain.Emit("KittySpend", "id", k.ID, "to", to.String(), "amount", itoa(amount))
	return ""
}

// Request asks the owner to approve a payout above the caps. The amount is
// held aside until the owner approves, rejects, or the request expires.
// Returns the request number and "" when queued, or 0 and a reason code
// when refused outright (the refusal is on the ledger).
func Request(cur realm, id string, to address, amount int64, memo string) (int64, string) {
	k, sess := agentKitty(cur, id)
	h := runtime.ChainHeight()
	expireRequests(k, h)
	reason := kittypolicy.OK
	switch {
	case k.Status == statusPaused:
		reason = reasonPaused
	case k.Policy.ExpiryHeight != 0 && h >= k.Policy.ExpiryHeight:
		reason = kittypolicy.Expired
	case !kittypolicy.Allowed(k.Policy, to.String()):
		reason = kittypolicy.NotAllowlisted
	case amount <= 0:
		reason = kittypolicy.BadAmount
	case len(k.Pending) >= maxPending:
		reason = reasonTooMany
	case amount > k.Balance:
		reason = reasonBalance
	}
	if reason != kittypolicy.OK {
		addDenial(k)
		recordAs(k, "denied", k.Agent, sess, to, amount, withMemo("request: "+reason, memo))
		return 0, reason
	}
	addBalance(k, -amount)
	addHeld(k, amount)
	seq := recordAs(k, "request", k.Agent, sess, to, amount, clean(memo))
	k.Pending = append(k.Pending, &Pending{
		Seq: seq, To: to, Amount: amount, Memo: clean(memo), ExpiresAt: h + pendingBlocks,
	})
	chain.Emit("KittyRequest", "id", k.ID, "seq", itoa(seq), "to", to.String(), "amount", itoa(amount))
	return seq, ""
}

// Approve pays out an open request. Caps are the owner's to override; the
// allowlist is not.
func Approve(cur realm, id string, seq int64) {
	k := ownerKitty(cur, id)
	expireRequests(k, runtime.ChainHeight())
	r := takeRequest(k, seq)
	if !kittypolicy.Allowed(k.Policy, r.To.String()) {
		panic("recipient is no longer allowlisted; reject instead")
	}
	addHeld(k, -r.Amount)
	addPaid(k, r.Amount)
	send(cur, r.To, r.Amount)
	record(k, "approved", k.Owner, r.To, r.Amount, "request #"+itoa(r.Seq))
}

// Reject returns an open request's held amount to the kitty.
func Reject(cur realm, id string, seq int64) {
	k := ownerKitty(cur, id)
	expireRequests(k, runtime.ChainHeight())
	r := takeRequest(k, seq)
	addHeld(k, -r.Amount)
	addBalance(k, r.Amount)
	record(k, "rejected", k.Owner, r.To, r.Amount, "request #"+itoa(r.Seq))
}

// ---- Read-only helpers (qeval) ----------------------------------------------

// Remaining is what the agent can still spend in the current window.
func Remaining(id string) int64 {
	k := mustGet(id)
	return kittypolicy.Remaining(k.Policy, k.Window, runtime.ChainHeight())
}

// Available is the kitty's spendable balance (excluding held requests).
func Available(id string) int64 { return mustGet(id).Balance }

// Totals is what all kitties hold (available, held for requests) and have
// paid out and refused. Available + held never exceeds the realm's ugnot.
func Totals() (balance, held, paid, denials int64) {
	return totalBalance, totalHeld, totalPaid, totalDenials
}

// ---- internals -------------------------------------------------------------

func mustBeCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
}

func key(n int64) string {
	s := strconv.FormatInt(n, 10)
	return strings.Repeat("0", 8-len(s)) + s
}

func mustGet(id string) *Kitty {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil || n <= 0 {
		panic("unknown kitty")
	}
	v := kitties.Get(key(n))
	if v == nil {
		panic("unknown kitty")
	}
	return v.(*Kitty)
}

func ownerKitty(cur realm, id string) *Kitty {
	mustBeCurrent(cur)
	k := mustGet(id)
	if cur.Previous().Address() != k.Owner {
		panic("owner only")
	}
	return k
}

// agentKitty checks the caller is the kitty's agent and, when one is bound,
// that the tx was signed by that session key. It also returns the session
// key that signed the tx, if any, for the ledger.
func agentKitty(cur realm, id string) (*Kitty, address) {
	mustBeCurrent(cur)
	k := mustGet(id)
	if k.Agent == "" || cur.Previous().Address() != k.Agent {
		panic("not this kitty's agent")
	}
	keyAddr, _, _, isSession := runtime.GetSessionInfo()
	if k.AgentSession != "" && (!isSession || keyAddr != k.AgentSession) {
		panic("must be signed by the bound session key")
	}
	if !isSession {
		keyAddr = ""
	}
	return k, keyAddr
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// record appends a ledger row (overwriting the oldest once maxLedger rows
// are kept) and returns the row's sequence number.
func record(k *Kitty, kind string, by, to address, amount int64, note string) int64 {
	return recordAs(k, kind, by, "", to, amount, note)
}

func recordAs(k *Kitty, kind string, by, session, to address, amount int64, note string) int64 {
	k.Seq++
	e := Entry{
		Seq: k.Seq, Height: runtime.ChainHeight(), Kind: kind,
		By: by, To: to, Amount: amount, Note: note, Session: session,
	}
	if len(k.Ledger) < maxLedger {
		k.Ledger = append(k.Ledger, e)
		return k.Seq
	}
	k.Ledger[k.Head] = e
	k.Head = (k.Head + 1) % maxLedger
	return k.Seq
}

// eachEntry calls fn on ledger rows, newest first, until fn returns true.
func eachEntry(k *Kitty, fn func(e Entry) bool) {
	n := len(k.Ledger)
	newest := n - 1
	if n == maxLedger {
		newest = (k.Head - 1 + maxLedger) % maxLedger
	}
	for i := 0; i < n; i++ {
		if fn(k.Ledger[(newest-i+n)%n]) {
			return
		}
	}
}

// expireRequests releases requests whose time ran out.
func expireRequests(k *Kitty, h int64) {
	kept := k.Pending[:0]
	for _, r := range k.Pending {
		if h >= r.ExpiresAt {
			addHeld(k, -r.Amount)
			addBalance(k, r.Amount)
			record(k, "expired", "", r.To, r.Amount, "request #"+itoa(r.Seq))
			continue
		}
		kept = append(kept, r)
	}
	k.Pending = kept
}

func takeRequest(k *Kitty, seq int64) *Pending {
	for i, r := range k.Pending {
		if r.Seq == seq {
			k.Pending = append(k.Pending[:i], k.Pending[i+1:]...)
			return r
		}
	}
	panic("no open request with that number")
}

func addBalance(k *Kitty, d int64) { k.Balance += d; totalBalance += d }
func addHeld(k *Kitty, d int64)    { k.Held += d; totalHeld += d }
func addPaid(k *Kitty, d int64)    { k.PaidOut += d; totalPaid += d }
func addDenial(k *Kitty)           { k.Denials++; totalDenials++ }

// lookup is mustGet without the panic, for pages.
func lookup(id string) (*Kitty, bool) {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil || n <= 0 {
		return nil, false
	}
	v := kitties.Get(key(n))
	if v == nil {
		return nil, false
	}
	return v.(*Kitty), true
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func withMemo(note, memo string) string {
	if m := clean(memo); m != "" {
		return note + " · " + m
	}
	return note
}

// clean makes agent-written text safe to render: one line, short, and with
// markdown control characters escaped.
func clean(s string) string {
	s = strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(s, "\n", " "), "\r", " "))
	runes := []rune(s)
	if len(runes) > maxMemo {
		runes = runes[:maxMemo]
	}
	var b strings.Builder
	for _, r := range runes {
		if strings.ContainsRune("\\`*_{}[]()<>#|!~", r) {
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
