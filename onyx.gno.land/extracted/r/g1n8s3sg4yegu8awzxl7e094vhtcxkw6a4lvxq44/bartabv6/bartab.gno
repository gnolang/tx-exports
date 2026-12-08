// Package bartab gives an AI agent a tab instead of a wallet.
//
// The owner opens a tab with ugnot, or with any GRC20 token in gno.land/r/nt/grc20reg (wugnot, GNS, ...), and names the
// agent's address. The agent orders payments, and on a token tab it can also order a swap on Gnoswap (buy an allowed
// token; the proceeds go straight to the owner, never to the agent). The agent orders payments; every order runs through
// gno.land/p/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/spendpolicy and is allowed (paid at once), held for the owner, or refused. Every decision, refusals
// included, is written to the tab's on-chain ledger and shown on the realm's Render page. The owner can approve or reject
// holds, add payees (a new or changed payee address waits out a hold period first) and freeze the tab in one call.
//
// Banker discipline (see SECURITY.md): the realm mints a RealmSend banker only inside the function that pays, keeps it
// in a local variable, and never stores or passes it anywhere. A stored banker would bypass every check here.
package bartabv6

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	sp "gno.land/p/g1n8s3sg4yegu8awzxl7e094vhtcxkw6a4lvxq44/spendpolicyv6"
	"gno.land/r/gnoswap/router"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	denom      = "ugnot"
	maxMemo    = 64
	maxIdemKey = 64
	maxTabs    = 1000
	maxPending = 20 // orders waiting for the owner, per tab; bounds Freeze, CloseTab and the tab page (measured in docs/GAS.md)
	maxSwapOut = 8  // tokens a tab may buy
	maxSlipBps = 1000
	maxHops    = 3   // pools per route, Gnoswap's own limit
	maxHoldSec = 30 * 86400
	swapWindow = 300 // seconds a swap order stays valid at the router
)

// routerAddr is the Gnoswap router proxy: the payee a swap pays, and the only spender a tab ever approves.
var routerAddr = chain.PackageAddress("gno.land/r/gnoswap/router")

type Hold struct {
	ID       int
	To       address
	Payee    string
	Amount   int64
	Memo     string
	Reason   string
	Created  int64
	Status   string // pending, paid, rejected, cancelled, refused:<reason>
	Kind     string // "" = payment, "swap"
	OutToken string // swap: token to buy
	Fee      int    // swap: pool fee tier of a one-pool swap (0 for a route)
	MinOut   int64  // swap: least the owner must receive
	Route    string // swap: the Gnoswap route, in:out:fee, or up to 3 pools joined by *POOL*
}

type Entry struct {
	Seq      int
	Time     int64
	Height   int64
	Actor    address
	Payee    string // payee name at the time, if To was a payee
	Action   string // open, topup, order, approve, reject, payee, caps, freeze, close
	Amount   int64
	To       address
	Decision string
	Note     string
}

type Tab struct {
	ID       int
	Owner    address
	Agent    address
	Policy   sp.Policy
	State    sp.State
	Holds    []*Hold
	Pending  []int // IDs of holds still waiting for the owner, oldest first (at most maxPending)
	Ledger   []Entry
	Idem     map[string]string
	Closed   bool
	Paid     int64            // total paid out to payees
	Served   int              // orders paid
	CutOff   int              // orders refused
	Held     int              // orders held
	Token    string           // "" = ugnot; else a grc20reg key such as gno.land/r/gnoland/wugnot.wugnot
	SwapOuts map[string]int64 // tokens the agent may buy on Gnoswap -> the most slippage under the router's own quote, in bps
	Swapped  int              // swaps filled
}

var (
	tabs []*Tab
)

// ---------- helpers

func now() int64 { return time.Now().Unix() }

func getTab(id int) *Tab {
	if id < 1 || id > len(tabs) {
		panic("no such tab")
	}
	return tabs[id-1]
}

func ownerTab(cur realm, id int) *Tab {
	t := getTab(id)
	if cur.Previous().Address() != t.Owner {
		panic("only the tab's owner can do this")
	}
	if t.Closed {
		panic("tab is closed")
	}
	return t
}

func (t *Tab) log(actor address, action string, amount int64, to address, decision, note string) {
	e := Entry{
		Seq: len(t.Ledger) + 1, Time: now(), Height: runtime.ChainHeight(), Actor: actor, Payee: payeeName(t, to),
		Action: action, Amount: amount, To: to, Decision: decision, Note: note,
	}
	t.Ledger = append(t.Ledger, e)
	chain.Emit("BarTab",
		"tab", strconv.Itoa(t.ID), "seq", strconv.Itoa(e.Seq), "action", action,
		"amount", strconv.FormatInt(amount, 10), "to", to.String(), "decision", decision, "note", note)
}

// received returns the ugnot the caller sent with this call. Only a direct user call (maketx call) is accepted, so the
// send envelope is the caller's own coins and not a balance some intermediate realm already held.
func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("call this directly with gnokey maketx call")
	}
	return unsafe.OriginSend().AmountOf(denom)
}

// pay is the only place a tab's funds leave the realm (swaps go through doSwap). The banker lives in this frame only;
// a token tab moves its token through the registry as this realm, from this realm's own balance.
func pay(cur realm, t *Tab, to address, amount int64) {
	if t.Token != "" {
		grc20reg.Transfer(0, cur, t.Token, to, amount)
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func payeeName(t *Tab, to address) string {
	if p, ok := sp.FindPayee(t.Policy, to); ok {
		return p.Name
	}
	return ""
}

// ---------- owner functions

// OpenTab opens a tab funded with the ugnot sent along (-send). The caller becomes the owner; agent is the only address
// that may order from it. Caps are in ugnot; payeeHoldSecs is the wait before a new or changed payee address is usable;
// expiresUnix 0 means the tab never expires. Returns the tab id.
func OpenTab(cur realm, agent address, perPayment, dailyCap, payeeHoldSecs, expiresUnix int64) int {
	amount := received(cur)
	if amount <= 0 {
		panic("send ugnot to fund the tab")
	}
	return openTab(cur.Previous().Address(), agent, "", amount, perPayment, dailyCap, payeeHoldSecs, expiresUnix)
}

// OpenTokenTab opens a tab funded with `amount` of a GRC20 token registered in gno.land/r/nt/grc20reg (token = its
// registry key, e.g. gno.land/r/gnoland/wugnot.wugnot). First approve this realm for the amount on the token's own realm
// (e.g. wugnot.Approve). Caps are in the token's base units. Returns the tab id.
func OpenTokenTab(cur realm, token string, amount int64, agent address, perPayment, dailyCap, payeeHoldSecs, expiresUnix int64) int {
	if grc20reg.Get(token) == nil {
		panic("unknown token: it must be registered in gno.land/r/nt/grc20reg")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	owner := cur.Previous().Address()
	grc20reg.TransferFrom(0, cur, token, owner, cur.Address(), amount)
	return openTab(owner, agent, token, amount, perPayment, dailyCap, payeeHoldSecs, expiresUnix)
}

func openTab(owner, agent address, token string, amount, perPayment, dailyCap, payeeHoldSecs, expiresUnix int64) int {
	if !agent.IsValid() {
		panic("invalid agent address")
	}
	if agent == owner {
		panic("the agent must be a different address from the owner")
	}
	if len(tabs) >= maxTabs {
		panic("too many tabs")
	}
	p := sp.Policy{PerPayment: perPayment, DailyCap: dailyCap, PayeeHoldSecs: payeeHoldSecs, ExpiresAt: expiresUnix}
	if e := sp.Validate(p); e != "" {
		panic(e)
	}
	t := &Tab{ID: len(tabs) + 1, Owner: owner, Agent: agent, Policy: p, State: sp.State{Balance: amount}, Idem: map[string]string{},
		Token: token, SwapOuts: map[string]int64{}}
	tabs = append(tabs, t)
	t.log(owner, "open", amount, agent, "ok", "")
	return t.ID
}

// TopUp adds the ugnot sent along to a tab.
func TopUp(cur realm, tabID int) {
	t := ownerTab(cur, tabID)
	if t.Token != "" {
		panic("a token tab is topped up with TopUpToken")
	}
	amount := received(cur)
	if amount <= 0 {
		panic("send ugnot to top up")
	}
	t.State.Balance += amount
	t.log(t.Owner, "topup", amount, "", "ok", "")
}

// TopUpToken adds `amount` of the tab's token (approve this realm first).
func TopUpToken(cur realm, tabID int, amount int64) {
	t := ownerTab(cur, tabID)
	if t.Token == "" {
		panic("a GNOT tab is topped up with TopUp")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	grc20reg.TransferFrom(0, cur, t.Token, t.Owner, cur.Address(), amount)
	t.State.Balance += amount
	t.log(t.Owner, "topup", amount, "", "ok", "")
}

// AllowSwap lets the agent buy outToken on Gnoswap with this token tab, and sets how far under the router's own on-chain
// quote the agent's minimum may be (maxSlipBps, 1..1000). Swaps also need the router as a payee (SetPayee with
// gno.land/r/gnoswap/router's address), so its payee hold, the caps, the daily cap and Freeze all apply to swaps too.
func AllowSwap(cur realm, tabID int, outToken string, maxSlip int64) {
	t := ownerTab(cur, tabID)
	if t.Token == "" {
		panic("swaps are for token tabs (wrap GNOT as wugnot)")
	}
	if outToken == t.Token || grc20reg.Get(outToken) == nil {
		panic("outToken must be another token registered in gno.land/r/nt/grc20reg")
	}
	if maxSlip < 1 || maxSlip > maxSlipBps {
		panic("maxSlip must be 1..1000 bps")
	}
	if _, ok := t.SwapOuts[outToken]; !ok && len(t.SwapOuts) >= maxSwapOut {
		panic("too many swap tokens")
	}
	t.SwapOuts[outToken] = maxSlip
	t.log(t.Owner, "allowswap", 0, "", "ok", outToken+" max "+strconv.FormatInt(maxSlip, 10)+" bps under quote")
}

// DisallowSwap removes a token from the swap list.
func DisallowSwap(cur realm, tabID int, outToken string) {
	t := ownerTab(cur, tabID)
	if _, ok := t.SwapOuts[outToken]; !ok {
		panic("not on the swap list")
	}
	delete(t.SwapOuts, outToken)
	t.log(t.Owner, "disallowswap", 0, "", "ok", outToken)
}

// SetPayee adds a payee or changes a payee's address. Either way the address is usable without a hold only after the
// tab's payee hold period. Setting the same address again keeps its current hold time.
func SetPayee(cur realm, tabID int, name string, to address) {
	t := ownerTab(cur, tabID)
	if e := sp.ValidName(name); e != "" {
		panic(e)
	}
	if !to.IsValid() {
		panic("invalid payee address")
	}
	usable := now() + t.Policy.PayeeHoldSecs
	for i, p := range t.Policy.Payees {
		if p.Name == name {
			if p.Addr == to {
				return
			}
			if _, taken := sp.FindPayee(t.Policy, to); taken {
				panic("address already belongs to another payee")
			}
			t.Policy.Payees[i] = sp.Payee{Name: name, Addr: to, UsableAt: usable}
			t.log(t.Owner, "payee", 0, to, "changed", name+" usable from "+when(usable))
			return
		}
	}
	next := t.Policy
	next.Payees = append(append([]sp.Payee{}, t.Policy.Payees...), sp.Payee{Name: name, Addr: to, UsableAt: usable})
	if e := sp.Validate(next); e != "" {
		panic(e)
	}
	t.Policy = next
	t.log(t.Owner, "payee", 0, to, "added", name+" usable from "+when(usable))
}

// RemovePayee removes a payee. Pending holds to that address are refused when approved.
func RemovePayee(cur realm, tabID int, name string) {
	t := ownerTab(cur, tabID)
	for i, p := range t.Policy.Payees {
		if p.Name == name {
			t.Policy.Payees = append(t.Policy.Payees[:i:i], t.Policy.Payees[i+1:]...)
			t.log(t.Owner, "payee", 0, p.Addr, "removed", name)
			return
		}
	}
	panic("no such payee")
}

// SetCaps changes the per-payment and daily caps.
func SetCaps(cur realm, tabID int, perPayment, dailyCap int64) {
	t := ownerTab(cur, tabID)
	next := t.Policy
	next.PerPayment, next.DailyCap = perPayment, dailyCap
	if e := sp.Validate(next); e != "" {
		panic(e)
	}
	t.Policy = next
	t.log(t.Owner, "caps", 0, "", "ok", strconv.FormatInt(perPayment, 10)+"/"+strconv.FormatInt(dailyCap, 10))
}

// SetPayeeHold changes how long a new or changed payee address waits before the agent can pay it without approval
// (0..30 days). It applies to payees added or changed from now on; an address already waiting keeps its own time, so a
// shorter hold never releases a pending one early.
func SetPayeeHold(cur realm, tabID int, secs int64) {
	t := ownerTab(cur, tabID)
	if secs < 0 || secs > maxHoldSec {
		panic("payee hold must be 0..2592000 seconds (30 days)")
	}
	next := t.Policy
	next.PayeeHoldSecs = secs
	if e := sp.Validate(next); e != "" {
		panic(e)
	}
	t.Policy = next
	t.log(t.Owner, "payeehold", 0, "", "ok", strconv.FormatInt(secs, 10)+" s for new or changed payees")
}

// Approve pays a held order. It re-checks the order against the tab as it is now: an approval lifts the soft limits
// (caps, payee hold) but never a hard one (frozen, expired, unknown payee, not enough balance).
func Approve(cur realm, tabID, holdID int) string {
	t := ownerTab(cur, tabID)
	h := pendingHold(t, holdID)
	t.unpend(holdID)
	if h.Kind == "swap" {
		// The owner lifts soft limits only: the swap list and the quote floor are re-checked against the pool as it is now.
		if g := t.swapGuard(h.OutToken, h.Route, h.Amount, h.MinOut); g != "" {
			h.Status = "refused:" + g
			t.log(t.Owner, "approve", h.Amount, h.To, "deny:"+g, "hold "+strconv.Itoa(h.ID))
			return "deny:" + g
		}
	}
	d := sp.Check(t.Policy, t.State, sp.Request{To: h.To, Amount: h.Amount, Now: now(), OwnerApproved: true})
	if d.Kind != sp.Allow {
		h.Status = "refused:" + d.Reason
		t.log(t.Owner, "approve", h.Amount, h.To, d.String(), "hold "+strconv.Itoa(h.ID))
		return d.String()
	}
	if h.Kind == "swap" {
		spent, got := doSwap(cur, t, h.OutToken, h.Route, h.Amount, h.MinOut)
		h.Status = "paid"
		t.log(t.Owner, "approve", spent, h.To, "allow", "hold "+strconv.Itoa(h.ID)+": swap, "+gotNote(h.OutToken, got))
		return "allow"
	}
	t.State = sp.Record(t.State, h.Amount, now())
	h.Status = "paid"
	t.Paid += h.Amount
	t.Served++
	pay(cur, t, h.To, h.Amount)
	t.log(t.Owner, "approve", h.Amount, h.To, "allow", "hold "+strconv.Itoa(h.ID))
	return "allow"
}

// Reject drops a held order.
func Reject(cur realm, tabID, holdID int) {
	t := ownerTab(cur, tabID)
	h := pendingHold(t, holdID)
	t.unpend(holdID)
	h.Status = "rejected"
	t.log(t.Owner, "reject", h.Amount, h.To, "rejected", "hold "+strconv.Itoa(h.ID))
}

func (t *Tab) unpend(holdID int) {
	for i, id := range t.Pending {
		if id == holdID {
			t.Pending = append(t.Pending[:i:i], t.Pending[i+1:]...)
			return
		}
	}
}

// cancelPending cancels every hold still waiting (O(pending), never O(all holds)) and returns how many.
func (t *Tab) cancelPending() int {
	n := len(t.Pending)
	for _, id := range t.Pending {
		t.Holds[id-1].Status = "cancelled"
	}
	t.Pending = nil
	return n
}

func pendingHold(t *Tab, holdID int) *Hold {
	if holdID < 1 || holdID > len(t.Holds) {
		panic("no such hold")
	}
	h := t.Holds[holdID-1]
	if h.Status != "pending" {
		panic("hold is " + h.Status)
	}
	return h
}

// Freeze is the kill switch: every later order is refused and every pending hold is cancelled, in this one call.
// Unfreeze lifts it.
func Freeze(cur realm, tabID int) {
	t := ownerTab(cur, tabID)
	if t.State.Frozen {
		return
	}
	t.State.Frozen = true
	n := t.cancelPending()
	t.log(t.Owner, "freeze", 0, "", "frozen", plural(n, "pending order")+" cancelled")
}

func Unfreeze(cur realm, tabID int) {
	t := ownerTab(cur, tabID)
	if !t.State.Frozen {
		return
	}
	t.State.Frozen = false
	t.log(t.Owner, "unfreeze", 0, "", "ok", "")
}

// CloseTab refunds what is left to the owner and closes the tab for good.
func CloseTab(cur realm, tabID int) {
	t := ownerTab(cur, tabID)
	left := t.State.Balance
	t.State.Balance = 0
	t.State.Frozen = true
	t.Closed = true
	t.cancelPending()
	if left > 0 {
		pay(cur, t, t.Owner, left)
	}
	t.log(t.Owner, "close", left, t.Owner, "closed", "refund")
}

// ---------- agent function

// Order asks the tab to pay `amount` ugnot to `to`. Only the tab's agent may call it. It never panics on a policy
// outcome, so refusals are recorded on-chain too. idemKey (optional) makes retries safe: the same key on the same tab
// returns the first answer and never pays twice. Returns "allow", "hold:<id>:<reason>" or "deny:<reason>".
func Order(cur realm, tabID int, to address, amount int64, memo, idemKey string) string {
	t := getTab(tabID)
	caller := cur.Previous().Address()
	if caller != t.Agent {
		panic("only the tab's agent can order")
	}
	if len(memo) > maxMemo || len(idemKey) > maxIdemKey {
		panic("memo or idemKey too long")
	}
	if idemKey != "" {
		if prev, ok := t.Idem[idemKey]; ok {
			return prev
		}
	}
	if to == routerAddr && !t.Closed {
		// The router is a payee only so that swaps pass the same caps; a plain transfer to it would just lose the tokens.
		t.CutOff++
		t.log(caller, "order", amount, to, "deny:router-is-for-swaps", memo)
		return t.remember(idemKey, "deny:router-is-for-swaps")
	}
	if t.Closed {
		// Refused like any other order, and written to the ledger like any other refusal: the ledger shows the agent
		// still trying after the owner closed the tab.
		t.CutOff++
		t.log(caller, "order", amount, to, "deny:closed", memo)
		return t.remember(idemKey, "deny:closed")
	}
	sessAddr, sessExp, _, isSession := runtime.GetSessionInfo()
	note := memo
	if isSession {
		note = memo + " [session " + sessAddr.String() + "]"
	}
	r := sp.Request{To: to, Amount: amount, Now: now(), SessionExpiresAt: sessExp}
	d := sp.Check(t.Policy, t.State, r)
	switch d.Kind {
	case sp.Allow:
		t.State = sp.Record(t.State, amount, r.Now)
		t.Paid += amount
		t.Served++
		pay(cur, t, to, amount)
		t.log(caller, "order", amount, to, "allow", note)
		return t.remember(idemKey, "allow")
	case sp.Hold:
		if queueFull(t) {
			// The owner has not answered the last maxPending holds: refuse rather than pile up more (each one would make
			// Freeze, CloseTab and the tab page more expensive).
			t.CutOff++
			t.log(caller, "order", amount, to, "deny:too-many-pending", note)
			return t.remember(idemKey, "deny:too-many-pending")
		}
		h := &Hold{ID: len(t.Holds) + 1, To: to, Payee: payeeName(t, to), Amount: amount, Memo: memo, Reason: d.Reason, Created: r.Now, Status: "pending"}
		t.Holds = append(t.Holds, h)
		t.Pending = append(t.Pending, h.ID)
		t.Held++
		t.log(caller, "order", amount, to, d.String(), note)
		return t.remember(idemKey, "hold:"+strconv.Itoa(h.ID)+":"+d.Reason)
	}
	t.CutOff++
	t.log(caller, "order", amount, to, d.String(), note)
	return t.remember(idemKey, d.String())
}

// SwapOrder asks a token tab to buy outToken on Gnoswap with exactly amountIn of the tab's token, through the pool with fee
// tier `fee` (100, 500, 3000 or 10000), receiving at least minOut. Only the tab's agent may call it. The order is checked
// like a payment of amountIn to the router (the router must be a payee: caps, daily cap, payee hold, expiry and Freeze all
// apply), and also: outToken must be on the tab's swap list, and minOut may not be lower than the router's own on-chain
// quote minus the owner's slippage limit, so an agent can't be talked into a junk price. What it buys goes straight to the
// owner. A swap the pool can't fill at minOut reverts and moves nothing. Same answers as Order.
func SwapOrder(cur realm, tabID int, outToken string, fee int, amountIn, minOut int64, memo, idemKey string) string {
	t := getTab(tabID)
	return swapOrder(cur, t, outToken, route(t.Token, outToken, fee), amountIn, minOut, memo, idemKey)
}

// SwapRouteOrder is SwapOrder through a multi-pool Gnoswap route, e.g. GNS -> wugnot -> tUSD:
//
//	gno.land/r/gnoswap/gns.GNS:gno.land/r/gnoland/wugnot.wugnot:3000*POOL*gno.land/r/gnoland/wugnot.wugnot:<tUSD key>:3000
//
// At most 3 pools; the route must start at the tab's token and end at outToken, each pool's output feeding the next.
// Only outToken needs to be on the swap list: the tokens in between never stay with the tab. Same checks and answers.
func SwapRouteOrder(cur realm, tabID int, outToken, path string, amountIn, minOut int64, memo, idemKey string) string {
	return swapOrder(cur, getTab(tabID), outToken, path, amountIn, minOut, memo, idemKey)
}

func swapOrder(cur realm, t *Tab, outToken, path string, amountIn, minOut int64, memo, idemKey string) string {
	caller := cur.Previous().Address()
	if t.Agent != caller {
		panic("only the tab's agent can order")
	}
	if len(memo) > maxMemo || len(idemKey) > maxIdemKey || len(path) > 600 {
		panic("memo, idemKey or route too long")
	}
	if idemKey != "" {
		if prev, seen := t.Idem[idemKey]; seen {
			return prev // a retry: the first answer, and no second swap
		}
	}
	note := memo
	if note != "" {
		note += " · "
	}
	note += "swap for " + symbol(outToken) + via(path) + ", min " + units(outToken, minOut)
	if t.Closed {
		t.CutOff++
		t.log(caller, "swap", amountIn, routerAddr, "deny:closed", note)
		return t.remember(idemKey, "deny:closed")
	}
	if g := t.swapGuard(outToken, path, amountIn, minOut); g != "" {
		t.CutOff++
		t.log(caller, "swap", amountIn, routerAddr, "deny:"+g, note)
		return t.remember(idemKey, "deny:"+g)
	}
	_, sessExp, _, _ := runtime.GetSessionInfo()
	r := sp.Request{To: routerAddr, Amount: amountIn, Now: now(), SessionExpiresAt: sessExp}
	d := sp.Check(t.Policy, t.State, r)
	switch d.Kind {
	case sp.Allow:
		spent, got := doSwap(cur, t, outToken, path, amountIn, minOut)
		t.log(caller, "swap", spent, routerAddr, "allow", note+": "+gotNote(outToken, got))
		return t.remember(idemKey, "allow")
	case sp.Hold:
		if queueFull(t) {
			t.CutOff++
			t.log(caller, "swap", amountIn, routerAddr, "deny:too-many-pending", note)
			return t.remember(idemKey, "deny:too-many-pending")
		}
		h := &Hold{ID: len(t.Holds) + 1, To: routerAddr, Payee: payeeName(t, routerAddr), Amount: amountIn, Memo: memo, Reason: d.Reason,
			Created: r.Now, Status: "pending", Kind: "swap", OutToken: outToken, Fee: singleFee(path), MinOut: minOut, Route: path}
		t.Holds = append(t.Holds, h)
		t.Pending = append(t.Pending, h.ID)
		t.Held++
		t.log(caller, "swap", amountIn, routerAddr, d.String(), note)
		return t.remember(idemKey, "hold:"+strconv.Itoa(h.ID)+":"+d.Reason)
	}
	t.CutOff++
	t.log(caller, "swap", amountIn, routerAddr, d.String(), note)
	return t.remember(idemKey, d.String())
}

// swapGuard returns "" or why a swap order is refused before the spending policy is asked.
func (t *Tab) swapGuard(outToken, path string, amountIn, minOut int64) string {
	if t.Token == "" {
		return "not-a-token-tab"
	}
	slip, ok := t.SwapOuts[outToken]
	if !ok {
		return "swap-not-allowed"
	}
	if g := checkRoute(t.Token, outToken, path); g != "" {
		return g
	}
	if amountIn <= 0 || amountIn > t.State.Balance {
		return "insufficient-balance"
	}
	if minOut <= 0 {
		return "no-min-out"
	}
	_, q, err := router.DrySwapRoute(t.Token, outToken, strconv.FormatInt(amountIn, 10), "EXACT_IN", path, "100", "1")
	if err != nil {
		return "no-quote"
	}
	quote, perr := strconv.ParseInt(q, 10, 64)
	if perr != nil || quote <= 0 {
		return "no-quote"
	}
	if minOut < quote/10000*(10000-slip)+(quote%10000)*(10000-slip)/10000 {
		return "min-out-below-quote"
	}
	if minOut > quote {
		return "quote-below-min-out" // the pool can't fill it now; refused and recorded instead of reverting at the router
	}
	return ""
}

// doSwap is the only place a swap happens. It approves the router for exactly amountIn, swaps, resets the approval to 0,
// measures what really left and arrived (balances before and after), records the spend and sends what was bought to the
// owner. Anything off panics, and a panic reverts the whole order.
func doSwap(cur realm, t *Tab, outToken, path string, amountIn, minOut int64) (int64, int64) {
	in, out := grc20reg.MustGet(t.Token), grc20reg.MustGet(outToken)
	me := cur.Address()
	inBefore, outBefore := in.BalanceOf(me), out.BalanceOf(me)
	grc20reg.Approve(0, cur, t.Token, routerAddr, amountIn)
	if singleFee(path) != 0 {
		router.ExactInSingleSwapRoute(cross(cur), t.Token, outToken, strconv.FormatInt(amountIn, 10), path,
			strconv.FormatInt(minOut, 10), "0", now()+swapWindow, "")
	} else {
		router.ExactInSwapRoute(cross(cur), t.Token, outToken, strconv.FormatInt(amountIn, 10), path, "100",
			strconv.FormatInt(minOut, 10), now()+swapWindow, "")
	}
	grc20reg.Approve(0, cur, t.Token, routerAddr, 0)
	spent, got := inBefore-in.BalanceOf(me), out.BalanceOf(me)-outBefore
	if spent <= 0 || spent > amountIn || spent > t.State.Balance {
		panic("router moved an unexpected amount")
	}
	if got < minOut {
		panic("router paid less than the minimum")
	}
	t.State = sp.Record(t.State, spent, now())
	t.Paid += spent
	t.Served++
	t.Swapped++
	grc20reg.Transfer(0, cur, outToken, t.Owner, got)
	return spent, got
}

func route(in, out string, fee int) string { return in + ":" + out + ":" + strconv.Itoa(fee) }

// hops splits a route into its pools: [in, out, fee] each. nil if it is not a well-formed route.
func hops(path string) [][]string {
	segs := strings.Split(path, "*POOL*")
	if len(segs) > maxHops {
		return nil
	}
	var out [][]string
	for _, sg := range segs {
		p := strings.Split(sg, ":")
		if len(p) != 3 || p[0] == "" || p[1] == "" || p[0] == p[1] {
			return nil
		}
		out = append(out, p)
	}
	return out
}

// checkRoute returns "" or why a route can't be used by a tab in token `in` buying `out`: it must start at the tab's
// token, end at outToken, chain each pool's output into the next, and use Gnoswap's fee tiers.
func checkRoute(in, out, path string) string {
	h := hops(path)
	if h == nil {
		return "bad-route"
	}
	for i, p := range h {
		if p[2] != "100" && p[2] != "500" && p[2] != "3000" && p[2] != "10000" {
			return "bad-fee"
		}
		if (i == 0 && p[0] != in) || (i > 0 && p[0] != h[i-1][1]) {
			return "bad-route"
		}
	}
	if h[len(h)-1][1] != out {
		return "bad-route"
	}
	return ""
}

// singleFee is the fee tier of a one-pool route, 0 for a multi-pool one.
func singleFee(path string) int {
	h := hops(path)
	if len(h) != 1 {
		return 0
	}
	f, _ := strconv.Atoi(h[0][2])
	return f
}

// via names the tokens a route passes through ("" for one pool): " via wugnot".
func via(path string) string {
	h := hops(path)
	if len(h) < 2 {
		return ""
	}
	s := " via"
	for _, p := range h[:len(h)-1] {
		s += " " + symbol(p[1])
	}
	return s
}

// symbol is the part of a registry key after the last dot (gno.land/r/gnoswap/gns.GNS -> GNS).
func symbol(key string) string {
	for i := len(key) - 1; i >= 0; i-- {
		if key[i] == '.' {
			return key[i+1:]
		}
	}
	return key
}

func gotNote(outToken string, got int64) string {
	return "got " + units(outToken, got) + " → owner"
}

func (t *Tab) remember(idemKey, answer string) string {
	if idemKey != "" {
		t.Idem[idemKey] = answer
	}
	return answer
}

// ---------- the public check

// Check answers, without paying, holding or writing anything, what Order would answer right now if `agent` asked tab
// tabID to pay `amount` to `payee`. Any wallet, bot or realm can call it, so a shop, an escrow or another agent framework
// can ask before it acts. kind is "allow", "hold" or "deny"; reason is a short code ("" for allow), the same codes the
// ledger uses: frozen (the owner's pause switch: Freeze/Unfreeze), closed, policy-expired, bad-amount, unknown-payee,
// insufficient-balance, overflow, payee-hold, over-per-payment, over-daily-cap, too-many-pending, router-is-for-swaps,
// plus two only a check can see: no-such-tab and not-tab-agent. A session key's own expiry is not known here, so an
// order signed by an expired session key can still be refused when it is placed. Check never panics.
func Check(tabID int, agent, payee address, amount int64) (kind, reason string) {
	if tabID < 1 || tabID > len(tabs) {
		return "deny", "no-such-tab"
	}
	t := tabs[tabID-1]
	if agent != t.Agent {
		return "deny", "not-tab-agent"
	}
	if payee == routerAddr && !t.Closed {
		return "deny", "router-is-for-swaps"
	}
	if t.Closed {
		return "deny", "closed"
	}
	d := sp.Check(t.Policy, t.State, sp.Request{To: payee, Amount: amount, Now: now()})
	if d.Kind == sp.Hold && queueFull(t) {
		return "deny", "too-many-pending"
	}
	return d.Kind.String(), d.Reason
}

// Paused reports whether the tab's owner has paused it (Freeze): every order and every check answers deny:frozen.
func Paused(tabID int) bool {
	if tabID < 1 || tabID > len(tabs) {
		return false
	}
	return tabs[tabID-1].State.Frozen
}

// ---------- reads

// TabCount returns the number of tabs opened.
func TabCount() int { return len(tabs) }

// Balance returns a tab's balance in its own unit (ugnot, or the token's base units).
func Balance(tabID int) int64 { return getTab(tabID).State.Balance }

// TokenOf returns a tab's token key, or "" for a GNOT tab.
func TokenOf(tabID int) string { return getTab(tabID).Token }

// LastDecision returns the newest ledger line of a tab as "action decision amount".
func LastDecision(tabID int) string {
	t := getTab(tabID)
	if len(t.Ledger) == 0 {
		return ""
	}
	e := t.Ledger[len(t.Ledger)-1]
	return e.Action + " " + e.Decision + " " + strconv.FormatInt(e.Amount, 10)
}

func plural(n int, word string) string {
	if n == 1 {
		return "1 " + word
	}
	return strconv.Itoa(n) + " " + word + "s"
}

// queueFull reports whether the tab already has maxPending orders waiting for the owner (payments and swaps alike).
func queueFull(t *Tab) bool {
	return len(t.Pending) >= maxPending
}
