package upatu

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1v9xnzjjturzv43mqzxk9k8vekztsz45kh06ve2/rosca/v2"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the realm on gnoweb (Markdown).
// Routes: "" home · "circle/<id>" detail · "user/<addr>" reputation.
// A bare "<id>" is accepted as a legacy alias for "circle/<id>".
// Action links are txlinks: they open prefilled transaction forms
// (Adena/gnoweb Actions) — the chain still enforces every rule.
func Render(path string) string {
	path = strings.Trim(path, "/")
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "circle/"))
		if err == nil {
			return renderCircle(id)
		}
	}
	if strings.HasPrefix(path, "user/") {
		return renderUser(strings.TrimPrefix(path, "user/"))
	}
	if path != "" {
		if id, err := strconv.Atoi(path); err == nil {
			return renderCircle(id)
		}
	}
	return renderHome()
}

func progressBar(bp int) string {
	filled := bp * 20 / 10000
	if filled > 20 {
		filled = 20
	}
	return strings.Repeat("█", filled) + strings.Repeat("░", 20-filled)
}

func moneyLink(label string, fn string, circleID int, send int64) string {
	b := txlink.NewLink(fn).AddArgs("circleID", strconv.Itoa(circleID))
	if send > 0 {
		b = b.SetSend(strconv.FormatInt(send, 10) + "ugnot")
	}
	return ufmt.Sprintf("[%s](%s)", label, b.URL())
}

func renderHome() string {
	out := "# Upatu Pool\n\n"
	out += "Rotating savings circles (chamas). Roster, contributions, deadlines and the payout queue are public realm state.\n\n"

	counts := map[int]int{}
	formings := []*Circle{}
	actives := []*Circle{}
	circlesTree.Iterate("", "", func(key string, value any) bool {
		if c, ok := value.(*Circle); ok {
			counts[c.state]++
			switch c.state {
			case StateForming:
				formings = append(formings, c)
			case StateActive:
				actives = append(actives, c)
			}
		}
		return false
	})

	out += "## At a glance\n\n"
	out += ufmt.Sprintf("- Circles: %d total · %d forming · %d active · %d completed · %d cancelled\n\n",
		circlesTree.Size(), counts[StateForming], counts[StateActive], counts[StateCompleted], counts[StateCancelled])

	if len(formings) > 0 {
		out += "## Open circles — join before they start\n\n"
		out += "| Circle | Members | Share / round | Deposit | |\n|---|---|---|---|---|\n"
		for _, c := range formings {
			out += ufmt.Sprintf("| [#%d %s](circle/%d) | %d/%d | %d ugnot | %d ugnot | %s |\n",
				c.id, c.name, c.id, len(c.members), c.maxMembers, c.contribution, c.deposit,
				moneyLink("Join", "JoinCircle", c.id, c.deposit))
		}
		out += "\n"
	}

	if len(actives) > 0 {
		out += "## Active circles\n\n"
		out += "| Circle | Round | Paid | Pot | Next payout | |\n|---|---|---|---|---|---|\n"
		for _, c := range actives {
			next := c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))].String()
			bp := rosca.ProgressBasisPoints(rosca.PaidCount(c.contributed), len(c.members))
			out += ufmt.Sprintf("| [#%d %s](circle/%d) | %d | %s %d/%d | %d ugnot | %s | %s |\n",
				c.id, c.name, c.id, c.round, progressBar(bp), rosca.PaidCount(c.contributed), len(c.members),
				c.roundPot, next, moneyLink("Contribute", "Contribute", c.id, c.contribution))
		}
		out += "\n"
	}

	if circlesTree.Size() == 0 {
		out += "No circles yet. Call `CreateCircle(name, contributionUgnot, maxMembers, depositUgnot, roundDays)` — or use the Actions tab — to start the first one.\n"
	}
	out += "\n---\n\n_Your savings reputation: append `user/<your-address>` to this URL._\n"
	return out
}

func renderCircle(id int) string {
	c := getCircle(id)
	out := ufmt.Sprintf("# Circle #%d — %s\n\n", c.id, c.name)
	out += ufmt.Sprintf("- Status: **%s**\n", stateName(c.state))
	out += ufmt.Sprintf("- Creator: %s\n", c.creator.String())
	out += ufmt.Sprintf("- Contribution per round: %d ugnot · Security deposit: %d ugnot\n", c.contribution, c.deposit)
	if c.state == StateActive {
		dl := time.Unix(c.roundDeadline, 0).UTC().Format("2006-01-02 15:04 UTC")
		out += ufmt.Sprintf("- Round %d deadline: %s (unix %d) — after this, anyone can CloseRound\n", c.round, dl, c.roundDeadline)
		bp := rosca.ProgressBasisPoints(rosca.PaidCount(c.contributed), len(c.members))
		out += ufmt.Sprintf("- Round progress: %s %d/%d paid · Pot: %d ugnot\n", progressBar(bp), rosca.PaidCount(c.contributed), len(c.members), c.roundPot)
		next := c.members[rosca.NextRecipient(c.payoutIndex, len(c.members))]
		out += ufmt.Sprintf("- Next payout (join-order queue): %s\n", next.String())
	}
	out += ufmt.Sprintf("- Total paid out: %d ugnot\n\n", c.totalPaidOut)

	out += "## Members (payout order)\n\n"
	out += "| # | Member | This round | Deposit |\n|---|---|---|---|\n"
	for i, m := range c.members {
		status := "⏳ waiting"
		if c.state == StateCompleted || c.state == StateCancelled {
			status = "—"
		} else if c.contributed[i] {
			status = "✅ paid"
		}
		dep := "—"
		if c.deposit > 0 {
			switch {
			case c.depositForfeited[i]:
				dep = "⚠️ forfeited"
			case c.depositPaid[i]:
				dep = "held"
			default:
				dep = "refunded"
			}
		}
		marker := ""
		if c.state == StateActive && i == rosca.NextRecipient(c.payoutIndex, len(c.members)) {
			marker = " ⬅ next payout"
		}
		out += ufmt.Sprintf("| %d | [%s](user/%s)%s | %s | %s |\n", i+1, m.String(), m.String(), marker, status, dep)
	}
	out += ufmt.Sprintf("\n_Round %d of %d — every member receives the pot once, in joining order._\n\n", c.round, len(c.members))

	if len(c.activity) > 0 {
		out += "## Recent activity\n\n"
		for i := len(c.activity) - 1; i >= 0; i-- {
			out += ufmt.Sprintf("- %s\n", c.activity[i])
		}
		out += "\n"
	}

	out += "## Actions\n\n"
	switch c.state {
	case StateForming:
		out += ufmt.Sprintf("- %s (attach the %d ugnot deposit, if any)\n", moneyLink("Join this circle", "JoinCircle", c.id, c.deposit), c.deposit)
		out += ufmt.Sprintf("- %s (creator only, needs 2+ members; starts automatically when full)\n", moneyLink("Start circle", "StartCircle", c.id, 0))
		out += ufmt.Sprintf("- %s (creator only; refunds deposits)\n", moneyLink("Cancel circle", "CancelCircle", c.id, 0))
	case StateActive:
		out += ufmt.Sprintf("- %s (attach exactly %d ugnot)\n", contributeLink(c), c.contribution)
		out += ufmt.Sprintf("- %s (only when everyone has paid)\n", moneyLink("Payout", "Payout", c.id, 0))
		out += ufmt.Sprintf("- %s (only after the round deadline)\n", moneyLink("Close round (defaulters)", "CloseRound", c.id, 0))
	case StateCompleted:
		out += "Circle completed — all deposits settled.\n"
	case StateCancelled:
		out += "Circle cancelled before starting — deposits refunded.\n"
	}
	out += "\n---\n\n[All circles](.)\n"
	return out
}

func contributeLink(c *Circle) string {
	b := txlink.NewLink("Contribute").
		AddArgs("circleID", strconv.Itoa(c.id), "amount", strconv.FormatInt(c.contribution, 10)).
		SetSend(strconv.FormatInt(c.contribution, 10) + "ugnot")
	return ufmt.Sprintf("[Contribute](%s)", b.URL())
}

func renderUser(addrStr string) string {
	who := address(addrStr)
	r := repOf(who)
	out := ufmt.Sprintf("# Savings reputation — %s\n\n", addrStr)
	out += "| Stat | Count |\n|---|---|\n"
	out += ufmt.Sprintf("| Rounds paid on time | %d |\n", r.PaidOnTime)
	out += ufmt.Sprintf("| Rounds defaulted | %d |\n", r.Defaults)
	out += ufmt.Sprintf("| Circles completed | %d |\n\n", r.Completed)

	joined := []int{}
	circlesTree.Iterate("", "", func(key string, value any) bool {
		if c, ok := value.(*Circle); ok && memberIndex(c, who) >= 0 {
			joined = append(joined, c.id)
		}
		return false
	})
	out += "## Circles joined\n\n"
	if len(joined) == 0 {
		out += "No circles yet.\n"
	} else {
		for _, id := range joined {
			out += ufmt.Sprintf("- [Circle #%d](circle/%d)\n", id, id)
		}
	}
	out += "\n---\n\n[All circles](.)\n"
	return out
}
