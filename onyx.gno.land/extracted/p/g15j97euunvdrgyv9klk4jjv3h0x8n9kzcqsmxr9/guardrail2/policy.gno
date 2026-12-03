// Package guardrail is the pure rule engine behind the Guardrail realm: a
// policy registry for spending limits.
//
// A Policy says how much, how often, and to whom an owner (a person, a DAO, an
// agent's operator) is willing to pay: a per-transaction cap, a budget per
// block window, a cooldown between payments, an allow list and a block list of
// recipients, a pause switch and an expiry height. Evaluate decides one
// proposed payment against a policy and the usage so far, and always answers
// with a stable reason code, so wallets, scripts, agents and other realms can
// act on the answer and show the reason to a human.
//
// This package never touches the chain: heights and addresses are passed in,
// which keeps every decision deterministic and unit-testable. It does not hold
// or move coins.
package guardrail2

import "strconv"

// Reason codes returned in Verdict.Code. The order below is the order the
// rules are checked in; the first rule that fails decides the verdict.
const (
	CodeOK           = "OK"
	CodePaused       = "PAUSED"
	CodeExpired      = "EXPIRED"
	CodeBadAmount    = "BAD_AMOUNT"
	CodeBadRecipient = "BAD_RECIPIENT"
	CodeBlocked      = "BLOCKED"
	CodeNotAllowed   = "NOT_ALLOWED"
	CodeOverTxCap    = "OVER_TX_CAP"
	CodeCooldown     = "COOLDOWN"
	CodeOverWindow   = "OVER_WINDOW"
)

// Policy is one spending policy. A zero limit means "no such rule".
type Policy struct {
	ID             int
	Owner          address
	Operator       address // optional: may record spends (but never edit the policy)
	Name           string
	Denom          string
	PerTxMax       int64     // largest single payment; 0 = no cap
	WindowBlocks   int64     // length of the budget window, in blocks; 0 = no window
	WindowMax      int64     // budget per window; 0 = no window
	CooldownBlocks int64     // minimum blocks between two recorded payments; 0 = none
	ExpiresAt      int64     // last block height at which the policy applies; 0 = never
	Paused         bool
	Allow          []address // if non-empty, only these recipients are allowed
	Block          []address // these recipients are never allowed
	Version        int       // starts at 1, +1 on every edit
	CreatedAt      int64
}

// Usage is what has been recorded against a policy so far.
type Usage struct {
	WindowStart int64 // height at which the current window opened
	Spent       int64 // recorded in the current window
	LastSpend   int64 // height of the latest recorded payment
	Count       int   // payments recorded in total
}

// Verdict is the answer to "may this payment go ahead?".
type Verdict struct {
	Allowed bool
	Code    string
	Detail  string // human-readable numbers behind the code
}

// String renders "OK" or "CODE: detail".
func (v Verdict) String() string {
	if v.Detail == "" {
		return v.Code
	}
	return v.Code + ": " + v.Detail
}

// Roll returns u as seen at height: if the window has run out, a fresh one
// opens at height with nothing spent. Windows are tumbling, not sliding.
func Roll(p *Policy, u Usage, height int64) Usage {
	if p.WindowBlocks == 0 {
		return u
	}
	if u.Count == 0 || u.WindowStart+p.WindowBlocks <= height {
		u.WindowStart = height
		u.Spent = 0
	}
	return u
}

// Remaining is how much of the window budget is left at height, or -1 when the
// policy has no window.
func Remaining(p *Policy, u Usage, height int64) int64 {
	if p.WindowBlocks == 0 {
		return -1
	}
	r := Roll(p, u, height)
	return p.WindowMax - r.Spent
}

// Evaluate decides whether paying amount to recipient is allowed under p at
// the given block height, given the usage so far. It changes nothing.
func Evaluate(p *Policy, u Usage, recipient string, amount, height int64) Verdict {
	if p.Paused {
		return deny(CodePaused, "the owner has paused this policy")
	}
	if p.ExpiresAt != 0 && height > p.ExpiresAt {
		return deny(CodeExpired, "expired at height "+itoa(p.ExpiresAt))
	}
	if amount <= 0 {
		return deny(CodeBadAmount, "amount must be greater than 0")
	}
	if amount > MaxAmount {
		return deny(CodeBadAmount, "amount is above the supported maximum "+itoa(MaxAmount))
	}
	if len(recipient) < 2 || recipient[:2] != "g1" || !address(recipient).IsValid() {
		return deny(CodeBadRecipient, "recipient is not a valid g1 address")
	}
	r := address(recipient)
	if contains(p.Block, r) {
		return deny(CodeBlocked, "recipient is on the block list")
	}
	if len(p.Allow) > 0 && !contains(p.Allow, r) {
		return deny(CodeNotAllowed, "recipient is not on the allow list")
	}
	if p.PerTxMax > 0 && amount > p.PerTxMax {
		return deny(CodeOverTxCap, itoa(amount)+" is above the per-payment cap "+itoa(p.PerTxMax))
	}
	if p.CooldownBlocks > 0 && u.Count > 0 && height < u.LastSpend+p.CooldownBlocks {
		wait := u.LastSpend + p.CooldownBlocks - height
		return deny(CodeCooldown, itoa(wait)+" more blocks until the next payment is allowed")
	}
	if p.WindowBlocks > 0 {
		left := Remaining(p, u, height)
		if amount > left {
			return deny(CodeOverWindow, itoa(amount)+" is above the "+itoa(left)+" left in this window (budget "+itoa(p.WindowMax)+" per "+itoa(p.WindowBlocks)+" blocks)")
		}
	}
	return Verdict{Allowed: true, Code: CodeOK}
}

// Apply returns the usage after a payment of amount at height. Call it only
// for a payment Evaluate allowed.
func Apply(p *Policy, u Usage, amount, height int64) Usage {
	u = Roll(p, u, height)
	u.Spent += amount // with no window this is simply a running total
	u.LastSpend = height
	u.Count++
	return u
}

func deny(code, detail string) Verdict { return Verdict{Code: code, Detail: detail} }

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
