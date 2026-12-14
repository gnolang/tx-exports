package hui

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/rosca"
)

// Render shows the list of circles at the realm root and a circle's ledger
// at "<id>". It is what gnoweb displays.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# Not found\n\nOpen a circle by its number, for example `:1`.\n\n[All circles](" + realmLink("") + ")"
	}
	c, ok := circles.Get(key(id)).(*Circle)
	if !ok {
		return "# Circle " + path + " does not exist\n\n[All circles](" + realmLink("") + ")"
	}
	return renderCircle(c)
}

func realmLink(sub string) string {
	if sub == "" {
		return "/r/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/hui"
	}
	return "/r/g1z3lpyjsgquuzr8h4zanh2wxy7v7v2gsz74unwc/hui:" + sub
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Hui: savings circles where the pot never touches the organizer\n\n")
	b.WriteString("A rotating savings circle (標會, tanda, susu, chit fund): every round each member pays in, one member takes the pot. ")
	b.WriteString("Here the pot sits in this realm, not in the organizer's pocket. Deposits cover missed payments, and every payment, bid and payout is on chain.\n\n")

	if circles.Size() == 0 {
		b.WriteString("No circles yet. Start one with [CreateCircle](" + realmLink("") + "$help&func=CreateCircle).\n")
		return b.String()
	}

	b.WriteString("| # | Circle | Each round | Seats | Mode | Status |\n")
	b.WriteString("|---|---|--:|--:|---|---|\n")
	circles.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Circle)
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %s | %d/%d | %s | %s |\n",
			c.id, c.name, realmLink(strconv.Itoa(c.id)), gnot(c.contribution),
			len(c.members), c.size, c.mode, c.statusLine()))
		return false
	})
	b.WriteString("\n[Start a circle](" + realmLink("") + "$help&func=CreateCircle)\n")
	return b.String()
}

func (c *Circle) statusLine() string {
	switch c.status {
	case StatusRunning:
		return ufmt.Sprintf("round %d of %d", c.settled+1, c.size)
	case StatusForming:
		return ufmt.Sprintf("forming, %d seat(s) open", c.size-len(c.members))
	}
	return c.status
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	id := strconv.Itoa(c.id)
	t := now()

	b.WriteString("# " + c.name + "\n\n")
	b.WriteString(ufmt.Sprintf("Circle #%d · %d members · %s per round · %s mode · organized by `%s`\n\n",
		c.id, c.size, gnot(c.contribution), c.mode, short(c.organizer)))

	// summary table
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Status | " + c.statusLine() + " |\n")
	b.WriteString("| Pot per round | " + gnot(c.fullPot()) + " |\n")
	b.WriteString("| Deposit to join | " + gnot(c.deposit()) + " (covers " + strconv.Itoa(c.depositUnits) + " missed round(s)) |\n")
	b.WriteString("| Round length | " + (time.Duration(c.period) * time.Second).String() + " |\n")
	if c.mode == ModeBid {
		b.WriteString("| Highest bid allowed | " + strconv.Itoa(c.capBps/100) + "% of the pot (" + gnot(rosca.MaxDiscount(c.fullPot(), c.capBps)) + ") |\n")
	}
	if len(c.allow) > 0 {
		b.WriteString("| Who can join | invite-only, " + strconv.Itoa(len(c.allow)) + " addresses |\n")
	} else {
		b.WriteString("| Who can join | anyone |\n")
	}
	b.WriteString("\n")

	switch c.status {
	case StatusForming:
		b.WriteString("## Seats\n\n")
		for i, m := range c.members {
			b.WriteString(ufmt.Sprintf("%d. `%s`, deposit %s\n", i+1, m.addr.String(), gnot(m.deposit)))
		}
		b.WriteString(ufmt.Sprintf("\n%d seat(s) open. [Join](%s$help&func=Join&id=%s) by sending exactly %dugnot.\n",
			c.size-len(c.members), realmLink(""), id, c.deposit()))
	case StatusRunning:
		r := c.rounds[c.settled]
		due := c.dueAt(r.n)
		b.WriteString(ufmt.Sprintf("## Round %d is open\n\n", r.n))
		if t < due {
			b.WriteString(ufmt.Sprintf("Payments close in %s. ", (time.Duration(due-t) * time.Second).String()))
		} else {
			b.WriteString("Payments are closed; anyone can [settle the round](" + realmLink("") + "$help&func=Settle&id=" + id + "). ")
		}
		paid := 0
		for _, p := range r.paid {
			if p {
				paid++
			}
		}
		b.WriteString(ufmt.Sprintf("%d of %d members have paid.", paid, c.size))
		if c.mode == ModeBid {
			if best, ok := rosca.HighestBid(r.bids); ok {
				b.WriteString(ufmt.Sprintf(" Highest bid: %s by `%s`.", gnot(best.Discount), short(c.members[best.Member].addr)))
			} else {
				b.WriteString(" No bids yet.")
			}
		}
		b.WriteString("\n\n")
		b.WriteString("[Pay](" + realmLink("") + "$help&func=Pay&id=" + id + ")")
		if c.mode == ModeBid {
			b.WriteString(" · [Bid](" + realmLink("") + "$help&func=Bid&id=" + id + ")")
		}
		b.WriteString(" · [Settle](" + realmLink("") + "$help&func=Settle&id=" + id + ")\n\n")
	}

	if len(c.rounds) > 0 {
		b.WriteString("## Ledger\n\n")
		b.WriteString("`paid` paid in · `deposit` covered by deposit · `MISSED` not covered · `took` took the pot · `+` share of the winning bid\n\n")
		b.WriteString("| Member |")
		for _, r := range c.rounds {
			b.WriteString(" R" + strconv.Itoa(r.n) + " |")
		}
		b.WriteString(" Deposit left |\n|---|")
		for range c.rounds {
			b.WriteString("---|")
		}
		b.WriteString("--:|\n")
		for i, m := range c.members {
			b.WriteString("| `" + short(m.addr) + "` |")
			for k, r := range c.rounds {
				b.WriteString(" " + c.cell(r, i, k < c.settled) + " |")
			}
			cellDeposit := gnot(m.deposit)
			if m.shortfall > 0 {
				cellDeposit += " (owes " + gnot(m.shortfall) + ")"
			}
			b.WriteString(" " + cellDeposit + " |\n")
		}
		b.WriteString("\n")

		if c.settled > 0 {
			b.WriteString("## Payouts\n\n| Round | Taken by | Pot | Bid | Paid out |\n|---|---|--:|--:|--:|\n")
			for k := 0; k < c.settled; k++ {
				r := c.rounds[k]
				who := "nobody (pot returned)"
				if r.winner >= 0 {
					who = "`" + short(c.members[r.winner].addr) + "`"
				}
				b.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n", r.n, who, gnot(r.pot), gnot(r.discount), gnot(r.payout)))
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("[All circles](" + realmLink("") + ")\n")
	return b.String()
}

func (c *Circle) cell(r *round, i int, settled bool) string {
	var parts []string
	switch {
	case r.paid[i]:
		parts = append(parts, "paid")
	case r.covered[i] > 0 && r.missing[i] == 0:
		parts = append(parts, "deposit")
	case r.missing[i] > 0:
		parts = append(parts, "MISSED")
	case !settled:
		parts = append(parts, "·")
	}
	if settled && r.winner == i {
		parts = append(parts, "**took "+gnot(r.payout)+"**")
	}
	if r.dividends[i] > 0 {
		parts = append(parts, "+"+gnot(r.dividends[i]))
	}
	return strings.Join(parts, " ")
}

// gnot formats ugnot as GNOT with up to 6 decimals, trailing zeros removed.
func gnot(u int64) string {
	neg := u < 0
	if neg {
		u = -u
	}
	whole := u / 1_000_000
	frac := u % 1_000_000
	s := strconv.FormatInt(whole, 10)
	if frac > 0 {
		f := strconv.FormatInt(frac, 10)
		f = strings.Repeat("0", 6-len(f)) + f
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
