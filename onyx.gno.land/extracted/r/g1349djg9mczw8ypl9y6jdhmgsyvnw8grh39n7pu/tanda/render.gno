package tanda

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used only when the realm is rendered outside a realm frame
// (for example from a test helper). On chain the path comes from the frame.
const fallbackPath = "gno.land/r/simsue/tanda"

// selfLink is the gnoweb prefix of this realm, such as /r/<addr>/tanda.
func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

// Render is the realm's whole UI: the circles at the root and one page each.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case strings.HasPrefix(path, "circle/"):
		id, ok := parseID(strings.TrimPrefix(path, "circle/"))
		if !ok || id > len(circles) {
			return "# Not found\n\nNo circle lives at this path.\n"
		}
		return renderCircle(circles[id-1])
	}
	return "# Not found\n\nNo page lives at this path.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Tanda\n\n")
	b.WriteString("A rotating savings circle, on chain. A fixed group pays the same amount every round ")
	b.WriteString("and one member takes the whole pot, in an order fixed when the circle starts. The ")
	b.WriteString("order, every payment, every missed round and every payout are public, and none of ")
	b.WriteString("them can be edited afterwards.\n\n")
	b.WriteString("The realm is not a custodian: the moment the last member of a round pays, the pot ")
	b.WriteString("leaves in that same transaction, and a round closes on its deadline whether or not ")
	b.WriteString("everyone paid, so one silent member cannot hold the money.\n\n")
	b.WriteString("Calls: `Create(name, amount, \"g1a,g1b,g1c\", 604800)` with the creator among the ")
	b.WriteString("members, `Contribute(id)` with the round's amount attached, `MarkDefault(id, member)` ")
	b.WriteString("after the deadline, or `CloseRound(id)` to close an expired round without waiting.\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet._\n")
		return b.String()
	}
	b.WriteString("## Circles\n\n")
	b.WriteString("| id | name | each round | members | round | next to receive | closes |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
	for _, c := range circles {
		b.WriteString("| [" + itoa(c.ID) + "](" + selfLink() + ":circle/" + itoa(c.ID) + ") | ")
		b.WriteString(c.Name + " | " + amountText(c.Amount) + " | " + itoa(len(c.Members)) + " | ")
		b.WriteString(roundText(c) + " | " + nextText(c) + " | ")
		if c.Finished {
			b.WriteString("finished |\n")
		} else {
			b.WriteString(c.Deadline.UTC().Format("2006-01-02 15:04 UTC") + " |\n")
		}
	}
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString("# Circle " + itoa(c.ID) + " - " + c.Name + "\n\n")
	b.WriteString("**Each member pays:** " + amountText(c.Amount) + " GNOT every round\n\n")
	b.WriteString("**Round:** " + roundText(c) + "\n\n")
	if c.Finished {
		b.WriteString("**State:** finished - every member has had a turn\n\n")
	} else {
		b.WriteString("**This round closes:** " + c.Deadline.UTC().Format("2006-01-02 15:04 UTC") + "\n\n")
		b.WriteString("**Paid so far:** " + amountText(c.Collected) + " of " + amountText(c.Amount*int64(activeCount(c))) + " GNOT\n\n")
		b.WriteString("**Next to receive:** " + nextText(c) + "\n\n")
	}

	b.WriteString("## Payout order\n\n")
	b.WriteString("| # | member | this round | standing |\n| --- | --- | --- | --- |\n")
	for i, m := range c.Members {
		b.WriteString("| " + itoa(i+1) + " | `" + m.String() + "` | " + paidText(c, i) + " | " + standingText(c, i) + " |\n")
	}

	if len(c.Receipts) > 0 {
		b.WriteString("\n## Payouts\n\n")
		b.WriteString("| round | to | paid | a full round | when |\n| --- | --- | --- | --- | --- |\n")
		for _, r := range c.Receipts {
			b.WriteString("| " + itoa(r.Round+1) + " | `" + short(r.To) + "` | " + amountText(r.Amount) + " | ")
			b.WriteString(amountText(r.Full) + " | " + r.At.UTC().Format("2006-01-02 15:04 UTC") + " |\n")
		}
	}

	if len(c.Misses) > 0 {
		b.WriteString("\n## Missed rounds\n\n")
		b.WriteString("| round | member | recorded |\n| --- | --- | --- |\n")
		for _, m := range c.Misses {
			b.WriteString("| " + itoa(m.Round+1) + " | `" + short(m.Who) + "` | " + m.At.UTC().Format("2006-01-02 15:04 UTC") + " |\n")
		}
	}

	b.WriteString("\n## What to call\n\n")
	if c.Finished {
		b.WriteString("This circle is over. Every payout above stays readable on chain.\n")
		return b.String()
	}
	b.WriteString("- pay this round: `Contribute(" + itoa(c.ID) + ")` with " + amountText(c.Amount) + " GNOT attached\n")
	b.WriteString("- record a missed payment after the deadline: `MarkDefault(" + itoa(c.ID) + ", \"g1...\")`\n")
	b.WriteString("- close an expired round: `CloseRound(" + itoa(c.ID) + ")`\n")
	return b.String()
}

func roundText(c *Circle) string {
	if c.Finished {
		return "done (" + itoa(len(c.Receipts)) + " payouts)"
	}
	return itoa(c.Round+1) + " of " + itoa(len(c.Members))
}

func nextText(c *Circle) string {
	r := recipientIndex(c)
	if r < 0 {
		return "nobody"
	}
	return "`" + short(c.Members[r]) + "`"
}

func paidText(c *Circle, i int) string {
	if c.Defaulted[i] {
		return "-"
	}
	if c.Paid[i] {
		return "paid"
	}
	return "waiting"
}

func standingText(c *Circle, i int) string {
	if c.Defaulted[i] {
		return "out (missed a round)"
	}
	if c.Finished {
		return "done"
	}
	if i < c.Round {
		return "already received"
	}
	if i == c.Round {
		return "receiving now"
	}
	return "in line"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

func itoa(n int) string { return strconv.Itoa(n) }

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }

func amountText(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	fracText := itoa64(frac)
	for len(fracText) < 6 {
		fracText = "0" + fracText
	}
	for len(fracText) > 2 && fracText[len(fracText)-1] == '0' {
		fracText = fracText[:len(fracText)-1]
	}
	return itoa64(whole) + "." + fracText
}

func parseID(raw string) (int, bool) {
	id, err := strconv.Atoi(raw)
	if err != nil || id < 1 {
		return 0, false
	}
	return id, true
}
