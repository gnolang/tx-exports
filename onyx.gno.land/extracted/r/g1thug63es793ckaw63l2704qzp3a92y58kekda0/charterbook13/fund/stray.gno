package fund

import (
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Test Dollar sent by mistake (review 5, m6): an investor who calls Transfer
// to the fund's address or to escrow, instead of Approve, would otherwise
// lose the money for good. Stray tokens are never part of the books.
//
//   - SweepStray moves them into the cash account, where nothing changes in
//     the books: they still count for nothing until the two keys decide.
//   - The manager then proposes either to return them to the sender
//     (ProposeStrayRefund) or to record them as a receipt from OTHER
//     (ProposeReceipt); the reviewer countersigns in the same period.
// Neither path can touch booked cash, escrow owed to subscribers or money set
// aside for restricted holders.

type strayRefund struct {
	id        int64
	to        address
	amount    int64
	period    int64
	paid      bool
	cancelled bool
}

// strayInCash is what the cash account holds beyond the books.
func strayInCash() int64 {
	s := token.BalanceOf(cashAddr()) - bookCash - totalHeld
	if s < 0 {
		return 0
	}
	return s
}

// SweepStray moves stray Test Dollar from the fund's own address and from
// escrow (beyond the subscriptions it holds) into the cash account. Manager,
// administrator or reviewer. No value leaves the fund; the books do not change.
func SweepStray(cur realm) int64 {
	assertMasterKey()
	requireLaunched()
	c := cur.Previous().Address()
	if c != manager && c != administrator && c != reviewer {
		panic("manager, administrator or valuation reviewer only")
	}
	var moved int64
	if b := token.BalanceOf(fundAddr()); b > 0 {
		checkErr(token.RealmTeller(0, cur).Transfer(0, cur, cashAddr(), b))
		moved += b
	}
	if b := token.BalanceOf(escrowAddr()) - escrowBook; b > 0 {
		esc := cur.Sub(escrowSub)
		checkErr(token.RealmTeller(0, esc).Transfer(0, esc, cashAddr(), b))
		moved += b
	}
	if moved == 0 {
		panic("no stray Test Dollar to move")
	}
	addTrail(roleName(c), ufmt.Sprintf("Stray Test Dollar moved into the cash account: %s tUSD. It is not in the books until both keys decide.", fmtAmt(moved)))
	return moved
}

// ProposeStrayRefund proposes to return stray Test Dollar from the cash
// account to the wallet that sent it. Manager only, while open.
func ProposeStrayRefund(cur realm, to address, amount int64) int64 {
	onlyRole(cur, manager, "manager")
	requireState(stateOpen)
	countProposal()
	if !to.IsValid() || isFundAccount(to) {
		panic("invalid address")
	}
	if amount <= 0 || amount > strayInCash() {
		panic("amount must be positive and within the stray Test Dollar in the cash account")
	}
	nextStray++
	strayRefunds.Set(pad(nextStray), &strayRefund{id: nextStray, to: to, amount: amount, period: cur0.n})
	addTrail("manager", ufmt.Sprintf("Stray refund #%d proposed: %s tUSD to %s.", nextStray, fmtAmt(amount), to.String()))
	return nextStray
}

// ApproveStrayRefund countersigns it in the same period and pays it.
// Reviewer only.
func ApproveStrayRefund(cur realm, id int64) {
	onlyRole(cur, reviewer, "valuation reviewer")
	requireState(stateOpen)
	r := getStrayRefund(id)
	if r.paid || r.cancelled {
		panic("stray refund is closed")
	}
	if r.period != cur0.n {
		panic("stray refund was proposed in an earlier period; propose it again")
	}
	if r.amount > strayInCash() {
		panic("the cash account does not hold this amount beyond the books")
	}
	r.paid = true
	c := cur.Sub(cashSub)
	checkErr(token.RealmTeller(0, c).Transfer(0, c, r.to, r.amount))
	addTrail("reviewer", ufmt.Sprintf("Stray refund #%d paid: %s tUSD to %s.", id, fmtAmt(r.amount), r.to.String()))
}

// CancelStrayRefund withdraws (manager) or declines (reviewer) it.
func CancelStrayRefund(cur realm, id int64) {
	assertMasterKey()
	requireLaunched()
	c := cur.Previous().Address()
	if c != manager && c != reviewer {
		panic("manager or valuation reviewer only")
	}
	r := getStrayRefund(id)
	if r.paid || r.cancelled {
		panic("stray refund is closed")
	}
	r.cancelled = true
	addTrail(roleName(c), ufmt.Sprintf("Stray refund #%d cancelled.", id))
}

func getStrayRefund(id int64) *strayRefund {
	v := strayRefunds.Get(pad(id))
	if v == nil {
		panic("unknown stray refund")
	}
	return v.(*strayRefund)
}

// renderStray is the desk's stray section (review 6, m2): what the cash
// account holds beyond the books, and each open stray refund with the address
// it would pay, so the reviewer sees where the money goes before approving.
func renderStray() string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("\n## Stray Test Dollar\n\nIn the cash account beyond the books: **%s tUSD**", fmtAmt(strayInCash())))
	if f := token.BalanceOf(fundAddr()); f > 0 {
		b.WriteString(ufmt.Sprintf("; at the fund's address, still to be moved: **%s tUSD**", fmtAmt(f)))
	}
	if e := token.BalanceOf(escrowAddr()) - escrowBook; e > 0 {
		b.WriteString(ufmt.Sprintf("; in escrow beyond the subscriptions: **%s tUSD**", fmtAmt(e)))
	}
	b.WriteString(".\n\n| Stray refund # | To | Amount | Period | |\n|---:|---|---:|---:|---|\n")
	strayRefunds.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*strayRefund)
		if r.period < cur0.n {
			return true // older ones are closed or stale
		}
		if !r.paid && !r.cancelled {
			b.WriteString(ufmt.Sprintf("| %d | %s | %s | %d | Reviewer: [approve](%s) |\n", r.id, r.to.String(), fmtAmt(r.amount), r.period, link("ApproveStrayRefund", "id", strconv.FormatInt(r.id, 10))))
		}
		return false
	})
	return b.String()
}
