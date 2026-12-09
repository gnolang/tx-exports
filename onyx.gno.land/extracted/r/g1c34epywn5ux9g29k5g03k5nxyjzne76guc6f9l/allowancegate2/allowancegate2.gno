// Package allowancegate is a spending-policy gate for AI agents on Gno.land.
//
// An owner funds the realm with testnet GNOT and sets a policy: a per-call
// cap, a rolling window cap (measured in blocks), and a recipient
// allowlist. An agent key can then pay allowlisted recipients through the
// realm, but never beyond the policy. Anything over the caps is queued for
// owner approval instead of going through. The owner can pause the gate or
// withdraw the remaining balance at any time.
//
// The point is simple: an agent with a hot key should not be able to drain
// a wallet because a prompt told it to. The policy lives on-chain, so the
// agent cannot talk its way around it.
package allowancegate2

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

const denom = "ugnot"

type payment struct {
	id     int
	to     address
	amount int64
	memo   string
	height int64
	status string // paid | queued | rejected
}

var (
	owner   address
	agent   address
	paused  bool
	perCall int64 // max ugnot per payment
	winCap  int64 // max ugnot per window
	winLen  int64 // window length in blocks
	winFrom int64 // height the current window started
	winUsed int64 // ugnot spent in the current window
	allow   = map[address]bool{}
	pays    []payment
)

func init(cur realm) {
	owner = cur.Previous().Address()
	agent = owner
	perCall = 1000000 // 1 GNOT
	winCap = 5000000  // 5 GNOT
	winLen = 10000    // roughly a day of blocks on the testnet
	winFrom = runtime.ChainHeight()
}

func caller(cur realm) address {
	if who := unsafe.OriginCaller(); who != address("") {
		return who
	}
	return cur.Previous().Address()
}

func mustOwner(cur realm) {
	if caller(cur) != owner {
		panic("only the owner can do that")
	}
}

func rollWindow() {
	h := runtime.ChainHeight()
	if h >= winFrom+winLen {
		winFrom = h
		winUsed = 0
	}
}

func send(cur realm, to address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func balance(cur realm) int64 {
	return banker.NewBanker(banker.BankerTypeRealmSend, cur).GetCoins(cur.Address()).AmountOf(denom)
}

// Fund tops up the gate. Anyone may fund it; only the policy spends it.
func Fund(cur realm) int64 {
	sent := unsafe.OriginSend().AmountOf(denom)
	if sent <= 0 {
		panic("send some ugnot with the call")
	}
	return balance(cur)
}

// SetPolicy updates the caps. Owner only.
func SetPolicy(cur realm, newPerCall, newWinCap, newWinLen int64) {
	mustOwner(cur)
	if newPerCall <= 0 || newWinCap < newPerCall || newWinLen <= 0 {
		panic("need 0 < perCall <= windowCap and windowLen > 0")
	}
	perCall, winCap, winLen = newPerCall, newWinCap, newWinLen
}

// SetAgent hands the spending key role to another address. Owner only.
func SetAgent(cur realm, who string) {
	mustOwner(cur)
	agent = address(who)
}

// Allow adds or removes a recipient from the allowlist. Owner only.
func Allow(cur realm, who string, ok bool) {
	mustOwner(cur)
	if ok {
		allow[address(who)] = true
	} else {
		delete(allow, address(who))
	}
}

// Pause freezes agent payments. Owner only; unpause with false.
func Pause(cur realm, on bool) {
	mustOwner(cur)
	paused = on
}

// Pay is the agent's spending call. Inside policy it pays immediately and
// returns "paid". Over a cap, or to a recipient not on the allowlist, it
// queues the payment for the owner and returns "queued:<id>".
func Pay(cur realm, to string, amount int64, memo string) string {
	if caller(cur) != agent {
		panic("only the agent key can pay")
	}
	if paused {
		panic("gate is paused")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if len(to) == 0 {
		panic("recipient required")
	}
	if len(memo) > 120 {
		memo = memo[:120]
	}
	rollWindow()
	p := payment{id: len(pays), to: address(to), amount: amount, memo: memo, height: runtime.ChainHeight()}
	if allow[p.to] && amount <= perCall && winUsed+amount <= winCap && amount <= balance(cur) {
		p.status = "paid"
		winUsed += amount
		pays = append(pays, p)
		send(cur, p.to, amount)
		return "paid"
	}
	p.status = "queued"
	pays = append(pays, p)
	return "queued:" + strconv.Itoa(p.id)
}

// Approve releases a queued payment. Owner only; caps do not apply because
// the owner is the policy.
func Approve(cur realm, id int) string {
	mustOwner(cur)
	if id < 0 || id >= len(pays) || pays[id].status != "queued" {
		panic("no such queued payment")
	}
	if pays[id].amount > balance(cur) {
		panic("gate balance too low")
	}
	pays[id].status = "paid"
	send(cur, pays[id].to, pays[id].amount)
	return "paid"
}

// Reject drops a queued payment. Owner only.
func Reject(cur realm, id int) string {
	mustOwner(cur)
	if id < 0 || id >= len(pays) || pays[id].status != "queued" {
		panic("no such queued payment")
	}
	pays[id].status = "rejected"
	return "rejected"
}

// Withdraw returns the whole remaining balance to the owner.
func Withdraw(cur realm) int64 {
	mustOwner(cur)
	b := balance(cur)
	if b > 0 {
		send(cur, owner, b)
	}
	return b
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# AllowanceGate\n\n")
	b.WriteString("A spending-policy gate for AI agents: the agent can pay, but only inside caps the owner set on-chain.\n\n")
	b.WriteString("- Owner: `" + string(owner) + "`\n")
	b.WriteString("- Agent: `" + string(agent) + "`\n")
	state := "open"
	if paused {
		state = "PAUSED"
	}
	b.WriteString("- Gate: " + state + "\n")
	b.WriteString("- Per-call cap: " + strconv.FormatInt(perCall, 10) + " ugnot\n")
	b.WriteString("- Window cap: " + strconv.FormatInt(winCap, 10) + " ugnot per " + strconv.FormatInt(winLen, 10) + " blocks")
	b.WriteString(" (used " + strconv.FormatInt(winUsed, 10) + " since height " + strconv.FormatInt(winFrom, 10) + ")\n")
	b.WriteString("- Allowlisted recipients: " + strconv.Itoa(len(allow)) + "\n\n")
	b.WriteString("## Payments\n\n")
	if len(pays) == 0 {
		b.WriteString("None yet. Fund the gate, allowlist a recipient, then call Pay.\n")
	}
	for i := len(pays) - 1; i >= 0 && i >= len(pays)-20; i-- {
		p := pays[i]
		b.WriteString("- #" + strconv.Itoa(p.id) + " " + p.status + " " +
			strconv.FormatInt(p.amount, 10) + " ugnot to `" + string(p.to) + "`")
		if p.memo != "" {
			b.WriteString(" — " + strings.ReplaceAll(p.memo, "\n", " "))
		}
		b.WriteString("\n")
	}
	return b.String()
}
