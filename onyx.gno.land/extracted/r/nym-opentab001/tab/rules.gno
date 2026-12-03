package tab

import (
	"time"
)

// This file is the whole policy. Every payment an agent makes, and every
// CanPay dry run, goes through check() and nothing else. Each rule carries
// a RULE marker; scripts/genlines.sh turns those markers into the line
// numbers the tab page links to, so "enforced by" always points at the
// line below it.

const (
	VerdictPay   = "PAY"
	VerdictAsk   = "ASK"
	VerdictBlock = "BLOCK"
)

// check decides what happens to a payment of amount ugnot to `to`.
// It never changes state, so the same function serves Pay and CanPay.
func check(t *Tab, to address, amount int64, at time.Time) (verdict, rule, reason string) {
	fee := feeFor(amount, t.FeeBps)

	// RULE:closed
	if t.Closed {
		return VerdictBlock, "closed", "this tab is closed"
	}
	// RULE:frozen
	if t.Frozen {
		return VerdictBlock, "frozen", "this tab is frozen (" + t.FrozenReason + ")"
	}
	// RULE:expiry
	if !t.ExpiresAt.IsZero() && !at.Before(t.ExpiresAt) {
		return VerdictBlock, "expiry", "this tab expired at " + t.ExpiresAt.UTC().Format(time.RFC3339)
	}
	// RULE:self
	if to == t.Agent {
		return VerdictBlock, "self", "the agent cannot pay itself"
	}
	// RULE:valid
	if !to.IsValid() {
		return VerdictBlock, "valid", "the recipient address is not valid"
	}
	// RULE:max
	if t.MaxPerPayment > 0 && amount > t.MaxPerPayment {
		return VerdictBlock, "max", gnot(amount) + " is over the " + gnot(t.MaxPerPayment) + " limit per payment"
	}
	// RULE:payee
	if !t.AnyPayee && !t.payees.Has(to.String()) {
		return VerdictBlock, "payee", "the recipient is not on this tab's allowlist"
	}
	// RULE:daily
	if left := t.leftInWindow(at); left >= 0 && amount > left {
		return VerdictBlock, "daily", gnot(amount) + " would break the 24h limit (" + gnot(left) + " left)"
	}
	// RULE:funds
	if amount > t.Balance || amount+fee > t.Balance {
		return VerdictBlock, "funds", "not enough on the tab (" + gnot(t.Balance) + " left, needs " + gnot(amount+fee) + " with fee)"
	}
	// RULE:ask
	if t.AskAbove > 0 && amount > t.AskAbove {
		return VerdictAsk, "ask", "payments over " + gnot(t.AskAbove) + " need the owner's approval"
	}
	return VerdictPay, "", "allowed"
}

// gnot formats ugnot as GNOT with up to 6 decimals, trimming zeros.
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := u / 1000000
	frac := u % 1000000
	s := itoa(whole)
	if frac > 0 {
		f := itoa(frac)
		for len(f) < 6 {
			f = "0" + f
		}
		for len(f) > 0 && f[len(f)-1] == '0' {
			f = f[:len(f)-1]
		}
		s += "." + f
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}
