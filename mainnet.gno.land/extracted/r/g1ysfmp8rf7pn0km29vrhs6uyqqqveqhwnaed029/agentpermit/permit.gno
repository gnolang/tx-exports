// Package agentpermit lets a person give an AI agent a narrow, revocable,
// expiring permission to act for them, and keeps a public log of everything
// the agent did or tried to do under it.
//
// An owner deposits ugnot, then grants a permit to an agent address with:
//   - a total budget and a per-action cap (ugnot)
//   - an optional allow-list of recipients
//   - a list of action scopes (for non-coin actions other realms can check)
//   - an expiry height and a rate limit (max actions per block window)
//
// The agent spends through Spend or records other actions through Act.
// Every attempt is checked against the permit; denied attempts are logged
// with the reason instead of failing silently. The owner can revoke at any
// time, and the change applies to the very next call.
package agentpermit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const denom = "ugnot"

// Action is one entry in a permit's audit log.
type Action struct {
	Height  int64
	Kind    string // "spend" or an action scope
	Target  string // recipient address or action target
	Amount  int64  // ugnot, 0 for non-coin actions
	Memo    string
	Allowed bool
	Reason  string // why it was denied ("" when allowed)
}

// Permit is a scoped grant from an owner to an agent.
type Permit struct {
	ID           string
	Owner        address
	Agent        address
	Label        string
	Budget       int64 // total ugnot the agent may spend
	PerAction    int64 // max ugnot per spend
	Spent        int64
	Recipients   []address // empty means any recipient
	Scopes       []string  // non-coin action scopes, e.g. "post:gno.land/r/demo/board"
	CreatedAt    int64     // block height
	ExpiresAt    int64     // block height; the permit is invalid at or after it
	MaxActions   int       // max allowed actions per window; 0 means no limit
	WindowBlocks int64
	WindowSpend  int64 // max ugnot spent per window; 0 means no limit
	Revoked      bool
	RevokedAt    int64
	Log          []Action
}

var (
	permits    = avl.NewTree() // id -> *Permit
	byOwner    = avl.NewTree() // owner -> []string ids
	byAgent    = avl.NewTree() // agent -> []string ids
	balances   = avl.NewTree() // owner -> int64 deposited ugnot not yet spent or withdrawn
	nextID     = 1
	totalSpent int64
	totalDeny  int
)

// ---- owner functions ----

// Deposit credits the ugnot sent with this call to the caller's balance.
// Permits draw from this balance when the agent spends.
func Deposit(cur realm) int64 {
	assertUserCall(cur)
	owner := cur.Previous().Address()
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic("only ugnot can be deposited")
		}
		amt += c.Amount
	}
	if amt <= 0 {
		panic("send ugnot with the call to deposit")
	}
	bal := balanceOf(owner) + amt
	balances.Set(owner.String(), bal)
	chain.Emit("Deposit", "owner", owner.String(), "amount", strconv.FormatInt(amt, 10))
	return bal
}

// Withdraw returns unspent ugnot from the caller's balance.
func Withdraw(cur realm, amount int64) int64 {
	assertUserCall(cur)
	owner := cur.Previous().Address()
	if amount <= 0 {
		panic("amount must be positive")
	}
	bal := balanceOf(owner)
	if amount > bal {
		panic("amount exceeds your balance")
	}
	balances.Set(owner.String(), bal-amount)
	send(cur, owner, amount)
	chain.Emit("Withdraw", "owner", owner.String(), "amount", strconv.FormatInt(amount, 10))
	return bal - amount
}

// Grant creates a permit for agent and returns its id.
// recipients and scopes are comma-separated lists ("" for none).
// An empty recipients list allows any recipient; an empty scopes list
// allows spending only. ttlBlocks must be positive.
func Grant(cur realm, agent address, label string, budget, perAction int64, recipients, scopes string, ttlBlocks int64, maxActions int, windowBlocks int64) string {
	assertUserCall(cur)
	return grant(cur.Previous().Address(), agent, label, budget, perAction, parseAddrs(recipients), parseList(scopes), ttlBlocks, maxActions, windowBlocks, 0)
}

// ---- presets: common permits in one call ----

// GrantAllowance lets agent spend up to perWindow ugnot in every window of
// windowBlocks blocks (for example a daily allowance), for `windows` windows,
// to any recipient.
func GrantAllowance(cur realm, agent address, label string, perWindow, windowBlocks int64, windows int64) string {
	assertUserCall(cur)
	if perWindow <= 0 || windowBlocks <= 0 || windows <= 0 {
		panic("perWindow, windowBlocks and windows must be positive")
	}
	return grant(cur.Previous().Address(), agent, label, perWindow*windows, perWindow, nil, nil,
		windowBlocks*windows, 0, windowBlocks, perWindow)
}

// GrantOneTime lets agent make a single payment of up to amount ugnot to `to`
// within ttlBlocks blocks.
func GrantOneTime(cur realm, agent address, label string, to address, amount, ttlBlocks int64) string {
	assertUserCall(cur)
	if !to.IsValid() {
		panic("invalid recipient")
	}
	return grant(cur.Previous().Address(), agent, label, amount, amount, []address{to}, nil, ttlBlocks, 1, ttlBlocks, 0)
}

// GrantSubscription lets agent pay `to` up to amount ugnot once per
// periodBlocks blocks, for `periods` periods.
func GrantSubscription(cur realm, agent address, label string, to address, amount, periodBlocks, periods int64) string {
	assertUserCall(cur)
	if !to.IsValid() {
		panic("invalid recipient")
	}
	if amount <= 0 || periodBlocks <= 0 || periods <= 0 {
		panic("amount, periodBlocks and periods must be positive")
	}
	return grant(cur.Previous().Address(), agent, label, amount*periods, amount, []address{to}, nil,
		periodBlocks*periods, 1, periodBlocks, 0)
}

func grant(owner, agent address, label string, budget, perAction int64, recipients []address, scopes []string, ttlBlocks int64, maxActions int, windowBlocks, windowSpend int64) string {
	if !agent.IsValid() {
		panic("invalid agent address")
	}
	if agent == owner {
		panic("agent must differ from owner")
	}
	if budget < 0 || perAction < 0 || windowSpend < 0 {
		panic("budget and caps cannot be negative")
	}
	if perAction > budget {
		panic("per-action cap cannot exceed the budget")
	}
	if ttlBlocks <= 0 {
		panic("ttlBlocks must be positive")
	}
	if maxActions < 0 || windowBlocks < 0 || ((maxActions > 0 || windowSpend > 0) && windowBlocks == 0) {
		panic("a rate limit or window spend cap needs windowBlocks > 0")
	}
	if len(label) > 80 {
		panic("label too long (max 80)")
	}

	now := runtime.ChainHeight()
	p := &Permit{
		ID:           strconv.Itoa(nextID),
		Owner:        owner,
		Agent:        agent,
		Label:        label,
		Budget:       budget,
		PerAction:    perAction,
		Recipients:   recipients,
		Scopes:       scopes,
		CreatedAt:    now,
		ExpiresAt:    now + ttlBlocks,
		MaxActions:   maxActions,
		WindowBlocks: windowBlocks,
		WindowSpend:  windowSpend,
	}
	nextID++
	permits.Set(p.ID, p)
	appendIndex(byOwner, owner.String(), p.ID)
	appendIndex(byAgent, agent.String(), p.ID)
	chain.Emit("Grant", "id", p.ID, "owner", owner.String(), "agent", agent.String())
	return p.ID
}

// Revoke stops a permit immediately. Only the owner can revoke.
func Revoke(cur realm, id string) {
	assertUserCall(cur)
	p := mustGet(id)
	if cur.Previous().Address() != p.Owner {
		panic("only the owner can revoke")
	}
	if p.Revoked {
		panic("already revoked")
	}
	p.Revoked = true
	p.RevokedAt = runtime.ChainHeight()
	chain.Emit("Revoke", "id", id)
}

// ---- agent functions ----

// Spend sends amount ugnot from the owner's deposit to `to`, if the permit
// allows it. A denied attempt is logged and returns (false, reason) rather
// than panicking, so the owner can see what the agent tried.
func Spend(cur realm, id string, to address, amount int64, memo string) (bool, string) {
	assertUserCall(cur)
	p := mustGet(id)
	caller := cur.Previous().Address()
	if caller != p.Agent {
		panic("only the permit's agent can use it")
	}
	memo = clip(memo, 140)
	reason := checkSpend(p, to, amount)
	a := Action{Height: runtime.ChainHeight(), Kind: "spend", Target: to.String(), Amount: amount, Memo: memo}
	if reason != "" {
		a.Reason = reason
		p.Log = append(p.Log, a)
		totalDeny++
		chain.Emit("Denied", "id", id, "reason", reason)
		return false, reason
	}
	a.Allowed = true
	p.Log = append(p.Log, a)
	p.Spent += amount
	totalSpent += amount
	balances.Set(p.Owner.String(), balanceOf(p.Owner)-amount)
	send(cur, to, amount)
	chain.Emit("Spend", "id", id, "to", to.String(), "amount", strconv.FormatInt(amount, 10))
	return true, ""
}

// Act records a non-coin action under one of the permit's scopes (for example
// "post:gno.land/r/demo/board"). Other realms can call Allowed first and then
// rely on this log as the agent's audit trail.
func Act(cur realm, id, scope, target, memo string) (bool, string) {
	assertUserCall(cur)
	p := mustGet(id)
	if cur.Previous().Address() != p.Agent {
		panic("only the permit's agent can use it")
	}
	memo = clip(memo, 140)
	target = clip(target, 140)
	reason := checkCommon(p)
	if reason == "" && !hasScope(p, scope) {
		reason = "scope not granted: " + scope
	}
	a := Action{Height: runtime.ChainHeight(), Kind: scope, Target: target, Memo: memo}
	if reason != "" {
		a.Reason = reason
		p.Log = append(p.Log, a)
		totalDeny++
		chain.Emit("Denied", "id", id, "reason", reason)
		return false, reason
	}
	a.Allowed = true
	p.Log = append(p.Log, a)
	chain.Emit("Act", "id", id, "scope", scope)
	return true, ""
}

// Record lets another realm check a permit and log an action in one call, so
// apps can build on Agent Permit. The agent is the account that signed the
// transaction (the origin caller), and the scope must name the calling realm:
// "<verb>:<calling realm path>", e.g. "claim:gno.land/r/me/bounties".
// A realm can therefore only use scopes the owner granted for that realm.
func Record(cur realm, id, scope, target, memo string) (bool, string) {
	caller := cur.Previous()
	if caller.IsUserCall() {
		panic("Record is for realms; agents call Act")
	}
	i := strings.Index(scope, ":")
	if i <= 0 || scope[i+1:] != caller.PkgPath() {
		panic("scope must be <verb>:" + caller.PkgPath())
	}
	p := mustGet(id)
	agent := unsafe.OriginCaller()
	memo = clip(memo, 140)
	target = clip(target, 140)
	reason := ""
	if agent != p.Agent {
		reason = "not this permit's agent"
	} else if reason = checkCommon(p); reason == "" && !hasScope(p, scope) {
		reason = "scope not granted: " + scope
	}
	a := Action{Height: runtime.ChainHeight(), Kind: scope, Target: target, Memo: memo}
	if reason != "" {
		a.Reason = reason
		p.Log = append(p.Log, a)
		totalDeny++
		chain.Emit("Denied", "id", id, "reason", reason)
		return false, reason
	}
	a.Allowed = true
	p.Log = append(p.Log, a)
	chain.Emit("Act", "id", id, "scope", scope)
	return true, ""
}

// ---- read-only checks for other realms and clients ----

// OwnerOf returns the account that granted permit id.
func OwnerOf(id string) address { return mustGet(id).Owner }

// Allowed reports whether agent may act under permit id with scope right now.
// Use scope "spend" to check spending ability in general.
func Allowed(id string, agent address, scope string) (bool, string) {
	v, ok := permits.Get(id).(*Permit)
	if !ok || v == nil {
		return false, "no such permit"
	}
	if agent != v.Agent {
		return false, "not this permit's agent"
	}
	if r := checkCommon(v); r != "" {
		return false, r
	}
	if scope != "spend" && !hasScope(v, scope) {
		return false, "scope not granted: " + scope
	}
	return true, ""
}

// Remaining returns how much of the budget is left, capped by the owner's balance.
func Remaining(id string) int64 {
	p := mustGet(id)
	left := p.Budget - p.Spent
	if b := balanceOf(p.Owner); b < left {
		left = b
	}
	if left < 0 {
		return 0
	}
	return left
}

// BalanceOf returns the owner's deposited, unspent ugnot.
func BalanceOf(owner address) int64 { return balanceOf(owner) }

// ---- checks ----

func checkCommon(p *Permit) string {
	h := runtime.ChainHeight()
	if p.Revoked {
		return "revoked"
	}
	if h >= p.ExpiresAt {
		return "expired"
	}
	if p.MaxActions > 0 && actionsInWindow(p, h) >= p.MaxActions {
		return "rate limit: " + strconv.Itoa(p.MaxActions) + " actions per " + strconv.FormatInt(p.WindowBlocks, 10) + " blocks"
	}
	return ""
}

func checkSpend(p *Permit, to address, amount int64) string {
	if r := checkCommon(p); r != "" {
		return r
	}
	if amount <= 0 {
		return "amount must be positive"
	}
	if !to.IsValid() {
		return "invalid recipient"
	}
	if amount > p.PerAction {
		return "over per-action cap"
	}
	if p.Spent+amount > p.Budget {
		return "over budget"
	}
	if p.WindowSpend > 0 && spentInWindow(p, runtime.ChainHeight())+amount > p.WindowSpend {
		return "over " + strconv.FormatInt(p.WindowSpend, 10) + " ugnot per " + strconv.FormatInt(p.WindowBlocks, 10) + " blocks"
	}
	if len(p.Recipients) > 0 && !containsAddr(p.Recipients, to) {
		return "recipient not allowed"
	}
	if amount > balanceOf(p.Owner) {
		return "owner balance too low"
	}
	return ""
}

// actionsInWindow counts allowed actions in the last WindowBlocks blocks.
func actionsInWindow(p *Permit, h int64) int {
	n := 0
	for i := len(p.Log) - 1; i >= 0; i-- {
		a := p.Log[i]
		if a.Height <= h-p.WindowBlocks {
			break
		}
		if a.Allowed {
			n++
		}
	}
	return n
}

// spentInWindow sums allowed spends in the last WindowBlocks blocks.
func spentInWindow(p *Permit, h int64) int64 {
	var n int64
	for i := len(p.Log) - 1; i >= 0; i-- {
		a := p.Log[i]
		if a.Height <= h-p.WindowBlocks {
			break
		}
		if a.Allowed && a.Kind == "spend" {
			n += a.Amount
		}
	}
	return n
}

func hasScope(p *Permit, scope string) bool {
	for _, s := range p.Scopes {
		if s == scope {
			return true
		}
	}
	return false
}

// ---- helpers ----

func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("call this function directly from a user account")
	}
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func mustGet(id string) *Permit {
	v, ok := permits.Get(id).(*Permit)
	if !ok || v == nil {
		panic("no such permit: " + id)
	}
	return v
}

func balanceOf(owner address) int64 {
	v, ok := balances.Get(owner.String()).(int64)
	if !ok {
		return 0
	}
	return v
}

func appendIndex(t *avl.Tree, key, id string) {
	var ids []string
	if v, ok := t.Get(key).([]string); ok {
		ids = v
	}
	t.Set(key, append(ids, id))
}

func parseList(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part != "" {
			out = append(out, clip(part, 100))
		}
	}
	if len(out) > 20 {
		panic("at most 20 entries")
	}
	return out
}

func parseAddrs(s string) []address {
	var out []address
	for _, part := range parseList(s) {
		a := address(part)
		if !a.IsValid() {
			panic("invalid recipient address: " + part)
		}
		out = append(out, a)
	}
	return out
}

func containsAddr(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func clip(s string, n int) string {
	if len(s) > n {
		return s[:n]
	}
	return s
}
