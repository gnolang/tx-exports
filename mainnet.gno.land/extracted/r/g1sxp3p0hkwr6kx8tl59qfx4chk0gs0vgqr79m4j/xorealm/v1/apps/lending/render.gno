package lending

import (
	"strconv"
	"strings"

	"gno.land/p/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/guard"
)

func ug(v int64) string { return strconv.FormatInt(v, 10) }

func ints(xs []int) string {
	if len(xs) == 0 {
		return "-"
	}
	p := make([]string, len(xs))
	for i, x := range xs {
		p[i] = strconv.Itoa(x)
	}
	return strings.Join(p, ",")
}

// Render shows the pool, the breaker, the guard model, held borrows and the
// latest receipts.
func Render(_ string) string {
	t, h := now(), height()
	var b strings.Builder
	b.WriteString("# XORealm lending demo\n\nA ugnot pool guarded by `p/xorealm/guard` v2: lending preset + breaker, a timelocked model that can only tighten, and a council review queue. Repay and withdrawals are never blocked. XDEMO collateral is a demo token with a council-set price; there is no liquidation.\n\n**Demo pool.** Only the council supplies ugnot, because the collateral is free. Borrowing works while the council keeps cash in the pool; every request, refused or paid, leaves a receipt below.\n\n")
	b.WriteString("| Pool | Value |\n|---|---|\n")
	b.WriteString("| Supplied | " + ug(supplied) + " ugnot |\n| Borrowed | " + ug(borrowed) + " ugnot |\n")
	b.WriteString("| Utilisation | " + ug(utilBps()/100) + "." + strings.Repeat("0", 2-len(ug(utilBps()%100))) + ug(utilBps()%100) + "% (review over " + ug(ReviewUtilBps/100) + "%, refuse over " + ug(MaxUtilBps/100) + "%) |\n")
	b.WriteString("| XDEMO price | " + ug(price) + " ugnot per " + ug(PriceScale) + " units |\n")
	b.WriteString("| Borrow outflow, last hour | " + ug(breaker.WindowOut(t)) + " of " + ug(MaxOutPerHour) + " ugnot |\n")
	if breaker.Paused {
		b.WriteString("| Breaker | **PAUSED**: " + breaker.Reason + " (since " + ug(breaker.TrippedAt) + "); new borrows are refused until the council resumes |\n")
	} else {
		b.WriteString("| Breaker | running (trips on: borrow outflow over the hourly limit, a " + ug(MaxMoveBps/100) + "% price move within the hour, utilisation over " + ug(MaxUtilBps/100) + "%) |\n")
	}
	cm := sw.Current(h)
	if cm.ID == 0 {
		b.WriteString("| Guard model | none (rules only) |\n")
	} else {
		b.WriteString("| Guard model | hub model " + strconv.Itoa(cm.ID) + " (`" + cm.SHA[:16] + "…`), may only tighten |\n")
	}
	if sw.HasPending && h < sw.ActivateAt {
		next := "remove the model"
		if sw.Pending.ID != 0 {
			next = "hub model " + strconv.Itoa(sw.Pending.ID)
		}
		b.WriteString("| Pending switch | " + next + " at height " + ug(sw.ActivateAt) + " |\n")
	}
	b.WriteString("\n## Held for the council\n\n")
	n := 0
	for _, hd := range holds.Items {
		if holds.Live(hd, t) {
			b.WriteString("- hold " + ug(hd.ID) + ": " + ug(hd.Amount) + " ugnot to " + hd.To + " (receipt " + ug(hd.Ref) + ")\n")
			n++
		}
	}
	if n == 0 {
		b.WriteString("none\n")
	}
	b.WriteString("\n## Latest receipts\n\n| # | Who | Amount | Rules | Model (scores) | Final | Why | Outcome |\n|---|---|---|---|---|---|---|---|\n")
	for i := nReceipt; i >= 1 && i > nReceipt-10; i-- {
		r := receiptNo(i)
		mv := "-"
		if r.modelV != guard.NotRun {
			mv = guard.VerdictName(r.modelV) + " (" + ints(r.scores) + ")"
		}
		b.WriteString("| " + strconv.Itoa(r.no) + " | " + r.who.String() + " | " + ug(r.amount) + " | " + guard.VerdictName(r.rule) +
			" | " + mv + " | " + guard.VerdictName(r.final) + " | " + explain(r) + " | " + outcomeAt(r, t) + " |\n")
	}
	return b.String()
}
