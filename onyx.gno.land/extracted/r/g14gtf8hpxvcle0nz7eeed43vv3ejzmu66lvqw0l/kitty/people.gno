package kitty

import (
	"math/bits"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14gtf8hpxvcle0nz7eeed43vv3ejzmu66lvqw0l/settle"
)

// userPageSize bounds the u/ page: anyone can add an address to a kitty, so
// the list is paged rather than unbounded.
const userPageSize = 20

// userScan bounds every loop over one address's kitties (the u/ page totals,
// DebtsOf) to the newest userScan, so nobody can make someone else's page
// expensive by adding them to many kitties.
const userScan = 100

// renderUser lists the kitties an address belongs to, newest first,
// userPageSize per page. The totals cover the newest userScan kitties; the
// next step, which needs the kitty's plan, only the kitties on this page.
func renderUser(a address, page int) string {
	var b strings.Builder
	b.WriteString("# Kitties of " + md(shortAddr(a)) + "\n\n")
	if !a.IsValid() {
		b.WriteString("> [!WARNING]\n> That is not a valid address. Paste a full `g1...` address, for example from your wallet.\n\n")
		b.WriteString(userForm(""))
		return b.String()
	}
	v := byMember.Get(string(a))
	if v == nil || len(v.([]int)) == 0 {
		b.WriteString("This address is not in any kitty yet. [Open one](" + realmLink("") + ").\n")
		return b.String()
	}
	ids := v.([]int)
	pages := (len(ids) + userPageSize - 1) / userPageSize
	if page < 1 || page > pages {
		return notFound()
	}
	var owe, owed int64
	other := ""
	recent, cut := newestKitties(a)
	if cut {
		other = " (newest " + strconv.Itoa(userScan) + " kitties)"
	}
	for _, kid := range recent {
		k := getKitty(kid)
		if k == nil {
			continue
		}
		if k.Unit != "" {
			if !cut {
				other = " (GNOT kitties only)"
			}
			continue
		}
		if bal := k.balance(a); bal < 0 {
			owe -= bal
		} else {
			owed += bal
		}
	}
	n := strconv.Itoa(len(ids)) + " kitties"
	if len(ids) == 1 {
		n = "1 kitty"
	}
	b.WriteString("In " + n + " · owes **" + gnot(owe) + " GNOT** · is owed **" + gnot(owed) + " GNOT**" + other + "\n\n")
	b.WriteString("| Kitty | Status | Balance | Next step |\n|---|---|---|---|\n")
	newest := len(ids) - 1 - (page-1)*userPageSize
	for i := newest; i >= 0 && i > newest-userPageSize; i-- {
		k := getKitty(ids[i])
		if k == nil {
			continue
		}
		bal := k.balance(a)
		b.WriteString("| [" + md(k.Name) + "](" + realmLink(strconv.Itoa(k.ID)) + ") | " + k.status() + " | " +
			signedGNOT(bal) + " " + k.unit() + " | " + k.nextStep(a, bal) + " |\n")
	}
	if pages > 1 {
		base := "u/" + string(a) + "/"
		b.WriteString("\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages))
		if page > 1 {
			b.WriteString(" · [newer](" + realmLink(base+strconv.Itoa(page-1)) + ")")
		}
		if page < pages {
			b.WriteString(" · [older](" + realmLink(base+strconv.Itoa(page+1)) + ")")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// newestKitties returns the IDs of a's newest userScan kitties, oldest
// first, and whether older ones were left out.
func newestKitties(a address) ([]int, bool) {
	v := byMember.Get(string(normAddr(string(a))))
	if v == nil {
		return nil, false
	}
	ids := v.([]int)
	cut := len(ids) > userScan
	if cut {
		ids = ids[len(ids)-userScan:]
	}
	return append([]int(nil), ids...), cut
}

// nextStep is what a should do next in k: pay someone, or wait to be paid.
// It uses the same plan as the kitty page, so both pages always agree.
func (k *Kitty) nextStep(a address, bal int64) string {
	if bal == 0 || k.Closed {
		return "—"
	}
	for _, t := range k.transfers() {
		if t.From == string(a) && k.Unit != "" {
			return "pay " + k.label(address(t.To)) + " " + gnot(t.Amount) + " " + k.unit()
		}
		if t.From == string(a) {
			return "[pay " + k.label(address(t.To)) + " " + gnot(t.Amount) + "](" +
				helpLinkSend("Settle", t.Amount, "id", strconv.Itoa(k.ID), "to", t.To) + ")"
		}
		if t.To == string(a) {
			return "receive " + gnot(t.Amount) + " from " + k.label(address(t.From))
		}
	}
	return "—"
}

// userForm looks up the kitties of an address: gnoweb sends it to
// "u?addr=...", which Render serves as the u/<address> page.
func userForm(value string) string {
	return "<gno-form path=\"u\">\n" +
		"  <gno-input name=\"addr\" placeholder=\"g1...\" description=\"Your address\" value=\"" + attr(value) + "\" />\n" +
		"</gno-form>\n\n"
}

// renderMembers is the member directory: role, joined, balance, paid, share
// and last activity.
func renderMembers(k *Kitty) string {
	var b strings.Builder
	st := k.stats()
	joined := map[address]int64{}
	last := map[address]int64{}
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind == KindJoin {
			joined[e.Payer] = e.Unix
		}
		last[e.Author] = e.Unix
		return true
	})
	u := " " + k.unit()
	b.WriteString(k.head("members"))
	b.WriteString(strconv.Itoa(len(k.active())) + " members")
	if n := len(k.Members) - len(k.active()); n > 0 {
		b.WriteString(", " + strconv.Itoa(n) + " left")
	}
	b.WriteString(".\n\n| Member | Role | Joined | Weight | Paid | Share | Balance | Last active |\n|---|---|---|---|---|---|---|---|\n")
	for _, m := range k.Members {
		role := "member"
		switch {
		case m.Addr == k.Creator:
			role = "creator"
		case k.isAdmin(m.Addr):
			role = "admin"
		case m.Left:
			role = "left"
		case m.Invited:
			role = "invited"
		}
		j, ok := joined[m.Addr]
		if !ok {
			j = k.Created
		}
		act := "—"
		if t, ok := last[m.Addr]; ok {
			act = ago(t)
		}
		b.WriteString("| [" + md(k.label(m.Addr)) + "](" + realmLink(strconv.Itoa(k.ID)+"/m/"+k.argName(m.Addr)) + ") | " + role + " | " +
			time.Unix(j, 0).UTC().Format("2 Jan 2006") + " | " + strconv.FormatInt(m.weight(), 10) + " | " +
			gnot(st.Paid[m.Addr]) + " | " + gnot(st.Share[m.Addr]) + " | " + signedGNOT(m.Net) + " | " + act + " |\n")
	}
	b.WriteString("\nAmounts in" + u + ". *Weight* counts in `all` splits (SetWeight).\n")
	return b.String()
}

// memberRows caps the member page's activity table.
const memberRows = 50

// renderMember is one member's page in a kitty: totals, balance over time
// and the money events that touched them (a void undoes its target).
func renderMember(k *Kitty, m *Member) string {
	if m == nil {
		return notFound()
	}
	var b strings.Builder
	id, a, u := strconv.Itoa(k.ID), m.Addr, " "+k.unit()
	var paid, share, sent, got, bal int64
	vals := []int64{0}
	type row struct {
		e      *Event
		d, bal int64
	}
	rows := []row{} // only the newest are rendered
	k.eachEvent(false, func(e *Event) bool {
		t, sign := e, int64(1)
		if e.Kind == KindVoid {
			t, sign = k.event(e.Target), -1
		}
		in, out := part(t, a)
		if in == 0 && out == 0 {
			return true
		}
		bal += sign * (in - out)
		vals = append(vals, bal)
		rows = append(rows, row{e, sign * (in - out), bal})
		if k.voidOf(e.ID) != 0 || e.Kind == KindVoid {
			return true
		}
		if e.Kind == KindExpense {
			paid += in
			share += out
		} else {
			sent += in
			got += out
		}
		return true
	})
	status := "member"
	switch {
	case m.Left:
		status = "left"
	case m.Invited:
		status = "invited"
	case a == k.Creator:
		status = "creator"
	}
	b.WriteString("# " + k.label(a) + " in " + md(k.Name) + "\n\n")
	b.WriteString("`" + string(a) + "` · " + status + " · [back to the kitty](" + realmLink(id) + ") · [all their kitties](" +
		realmLink("u/"+string(a)) + ")\n\n")
	b.WriteString("Balance **" + signedGNOT(m.Net) + u + "** · next step: " + k.nextStep(a, m.Net) + "\n\n")
	b.WriteString("| Paid for expenses | Their shares | Payments sent | Payments received |\n|---|---|---|---|\n")
	b.WriteString("| " + gnot(paid) + " | " + gnot(share) + " | " + gnot(sent) + " | " + gnot(got) + " |\n\n")
	if len(rows) == 0 {
		return b.String() + "No money has moved for " + k.label(a) + " yet.\n"
	}
	b.WriteString("## Balance over time\n\n" + lineChart(vals) + "\n\n## Activity\n\n")
	b.WriteString("| # | When (UTC) | What | Change | Balance |\n|---|---|---|---|---|\n")
	for i := len(rows) - 1; i >= 0 && i >= len(rows)-memberRows; i-- {
		r := rows[i]
		what := k.describe(r.e)
		if k.voidOf(r.e.ID) != 0 {
			what = "~~" + what + "~~"
		}
		b.WriteString("| " + k.evLink(r.e.ID) + " | " + r.e.When().Format("Jan 2 15:04") + " | " + what + " | " +
			signedGNOT(r.d) + " | " + signedGNOT(r.bal) + " |\n")
	}
	if len(rows) > memberRows {
		b.WriteString("\nThe " + strconv.Itoa(memberRows) + " newest of " + strconv.Itoa(len(rows)) + "; the [history](" +
			realmLink(id+"/history") + ") has the rest.\n")
	}
	return b.String()
}

// lineChart draws vals (oldest first) as a line over a zero axis, labelled
// with the last value.
func lineChart(vals []int64) string {
	const h, pad = 140, 14
	lo, hi := int64(0), int64(0)
	for _, v := range vals {
		if v < lo {
			lo = v
		}
		if v > hi {
			hi = v
		}
	}
	span := hi - lo // |balance| <= 1e18: no overflow
	if span == 0 {
		span = 1
	}
	y := func(v int64) int { return pad + barWidth(hi-v, span, h-2*pad) }
	n := len(vals) - 1
	if n == 0 {
		n = 1
	}
	var pts strings.Builder
	for i, v := range vals {
		pts.WriteString(strconv.Itoa(pad+i*(chartWidth-2*pad-60)/n) + "," + strconv.Itoa(y(v)) + " ")
	}
	last := vals[len(vals)-1]
	color := colorOwed
	if last < 0 {
		color = colorOwes
	}
	svg := svgOpen(chartWidth, h) + line(pad, y(0), chartWidth-pad, y(0), colorAxis) +
		`<polyline fill="none" stroke="` + colorBar + `" stroke-width="2" points="` + pts.String() + `"/>` +
		text(chartWidth-pad, y(last)+4, signedShort(last), color, "end") + "</svg>"
	return image("Balance over time", svg)
}

// renderPay is one member's to-do: whom they pay (with a pay button for
// each) and who pays them.
func renderPay(k *Kitty, m *Member) string {
	if m == nil {
		return notFound()
	}
	var b strings.Builder
	id := strconv.Itoa(k.ID)
	b.WriteString(k.head("payments for " + k.label(m.Addr)))
	pay, recv := settle.PlanFor(k.transfers(), string(m.Addr))
	bal := k.balance(m.Addr)
	b.WriteString("Balance: **" + signedGNOT(bal) + " " + k.unit() + "**\n\n")
	if len(pay) == 0 && len(recv) == 0 {
		return b.String() + "✓ Nothing to pay or receive.\n"
	}
	if len(pay) > 0 {
		b.WriteString("## To pay\n\n")
		for _, t := range pay {
			to := address(t.To)
			b.WriteString("- **" + k.label(to) + "**: " + gnot(t.Amount) + " " + k.unit() + "\n")
			if !k.Closed && k.Unit == "" {
				b.WriteString("\n" + button(helpLinkSend("Settle", t.Amount, "id", id, "to", string(to)), "Pay "+gnotShort(t.Amount)+" GNOT", "success") + "\n")
			}
		}
		b.WriteString("\n")
	}
	if len(recv) > 0 {
		b.WriteString("## To receive\n\n")
		for _, t := range recv {
			from := address(t.From)
			b.WriteString("- from **" + k.label(from) + "**: " + gnot(t.Amount) + " " + k.unit() + "\n")
			if !k.Closed {
				b.WriteString("\n" + button(helpLink("RecordPayment", "id", id, "from", k.argName(from), "amount", gnot(t.Amount), "note", "cash"),
					"Got it in cash", "outline") + button(helpLink("Nudge", "id", id, "who", k.argName(from)), "Nudge", "outline") + "\n")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}

// renderBetween lists what passed between two members: expenses one paid
// and the other shares, and payments between them. "x owes y" here is the
// gross debt from those expenses, before payments to or from anyone else.
func renderBetween(k *Kitty, x, y *Member) string {
	if x == nil || y == nil || x.Addr == y.Addr {
		return notFound()
	}
	var b strings.Builder
	b.WriteString(k.head(k.label(x.Addr) + " and " + k.label(y.Addr)))
	var net int64 // > 0: y owes x
	n := 0
	b.WriteString("| # | What | Effect |\n|---|---|---|\n")
	k.eachEvent(false, func(e *Event) bool {
		if !e.Kind.moves() || k.voidOf(e.ID) != 0 {
			return true
		}
		d := pairEffect(e, x.Addr, y.Addr)
		if d == 0 {
			return true
		}
		net += d
		if n++; n <= pageRows {
			eff := k.label(y.Addr) + " owes " + k.label(x.Addr) + " " + gnot(d)
			if d < 0 {
				eff = k.label(x.Addr) + " owes " + k.label(y.Addr) + " " + gnot(-d)
			}
			b.WriteString("| " + k.evLink(e.ID) + " | " + k.describe(e) + " | " + eff + " more |\n")
		}
		return true
	})
	if n == 0 {
		return k.head(k.label(x.Addr)+" and "+k.label(y.Addr)) + "Nothing passed directly between them.\n"
	}
	u := " " + k.unit()
	b.WriteString("\n")
	switch {
	case net > 0:
		b.WriteString("**Between the two of them, " + k.label(y.Addr) + " owes " + k.label(x.Addr) + " " + gnot(net) + u + ".**")
	case net < 0:
		b.WriteString("**Between the two of them, " + k.label(x.Addr) + " owes " + k.label(y.Addr) + " " + gnot(-net) + u + ".**")
	default:
		b.WriteString("**Between the two of them, they are square.**")
	}
	b.WriteString(" The kitty's plan nets everyone together, so it may route this through others.\n")
	return b.String()
}

// pairEffect is how much event e makes y owe x (negative: x owes y),
// counting only what passes between the two.
func pairEffect(e *Event, x, y address) int64 {
	switch e.Kind {
	case KindSettle, KindPayment:
		switch {
		case e.Payer == y && e.To == x:
			return -e.Amount
		case e.Payer == x && e.To == y:
			return e.Amount
		}
		return 0
	case KindExpense:
		// The part of y's share that x paid for, and vice versa, pro rata to
		// each payer's part of the bill.
		var d int64
		paidX, paidY := paidBy(e, x), paidBy(e, y)
		for i, a := range e.SharedBy {
			if a == y && paidX > 0 {
				d += mulDiv(e.ShareAmt[i], paidX, e.Amount)
			}
			if a == x && paidY > 0 {
				d -= mulDiv(e.ShareAmt[i], paidY, e.Amount)
			}
		}
		return d
	}
	return 0
}

func paidBy(e *Event, a address) int64 {
	for _, p := range e.Payers() {
		if p.Member == a {
			return p.Amount
		}
	}
	return 0
}

// mulDiv is a*b/c rounded down, exact for 0 <= a, b <= c (128-bit
// product).
func mulDiv(a, b, c int64) int64 {
	if c <= 0 || a <= 0 || b <= 0 {
		return 0
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	q, _ := bits.Div64(hi, lo, uint64(c)) // hi < c because a, b <= c
	return int64(q)
}
