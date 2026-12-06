package taverncircles

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
	circlelogic "gno.land/p/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/circlelogic"
)

// BaseURL is this realm's gnoweb path. The deploy script rewrites the
// deployer address segment when publishing under a different key.
const BaseURL = "/r/g1ptnql45kpx8n7cqpuq3p7k447s2947ms6c8rku/taverncircles"

func circleURL(id int) string {
	return ufmt.Sprintf("%s:circle/%d", BaseURL, id)
}

func saverURL(addr address) string {
	return ufmt.Sprintf("%s:saver/%s", BaseURL, addr.String())
}

func actionURL(funcName string, args string) string {
	if args == "" {
		return ufmt.Sprintf("%s$help&func=%s", BaseURL, funcName)
	}
	return ufmt.Sprintf("%s$help&func=%s&%s", BaseURL, funcName, args)
}

func statusName(status int) string {
	switch status {
	case StatusOpen:
		return "🟢 Open — filling up"
	case StatusActive:
		return "🔵 Active — rounds running"
	case StatusCompleted:
		return "✅ Completed"
	case StatusCancelled:
		return "⚪ Cancelled"
	}
	return "unknown"
}

// peekStats reads stats without creating an entry (Render must not mutate).
func peekStats(addr address) *SaverStats {
	v := savers.Get(addr.String())
	if v == nil {
		return &SaverStats{}
	}
	return v.(*SaverStats)
}

func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if path == "how" {
		return renderHow()
	}
	if path == "leaderboard" {
		return renderLeaderboard()
	}
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "circle/"))
		if err != nil {
			return "# 404\n\nUnknown circle."
		}
		v := circles.Get(strconv.Itoa(id))
		if v == nil {
			return "# 404\n\nUnknown circle."
		}
		return renderCircle(v.(*Circle))
	}
	if strings.HasPrefix(path, "saver/") {
		addrStr := strings.TrimPrefix(path, "saver/")
		if len(addrStr) < 10 || !strings.HasPrefix(addrStr, "g1") {
			return "# 404\n\nUnknown saver."
		}
		return renderSaver(address(addrStr))
	}
	return "# 404\n\nUnknown page."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍄 Tavern Circles\n\n")
	b.WriteString("**Rotating savings circles (ROSCAs) on Gno.land.** Save together, take turns receiving the pot — escrow, rotation, and default handling enforced by the realm, no trusted treasurer.\n\n")
	b.WriteString(ufmt.Sprintf("Circles created: **%d** · Pots paid out: **%s**\n\n",
		nextID, circlelogic.FormatUgnot(totalPots)))
	b.WriteString(ufmt.Sprintf("[How it works](%s:how) · [Leaderboard](%s:leaderboard) · [Create a circle](%s)\n\n",
		BaseURL, BaseURL, actionURL("CreateCircle", "")))

	b.WriteString("## 🟢 Open circles — join one\n\n")
	open := 0
	circles.Iterate("", "", func(key string, value any) bool {
		c := value.(*Circle)
		if c.status == StatusOpen {
			open++
			if open <= 20 {
				b.WriteString(ufmt.Sprintf("- [%s](%s) — %s/round · %d/%d members · round every %s · join cost %s (first round + bond) · [Join](%s)\n",
					sanitize.InlineText(c.name), circleURL(c.id),
					circlelogic.FormatUgnot(c.contribution),
					len(c.members), c.memberCap,
					c.roundDur.String(),
					circlelogic.FormatUgnot(circlelogic.JoinCost(c.contribution)),
					actionURL("Join", "id="+strconv.Itoa(c.id))))
			}
		}
		return false
	})
	if open == 0 {
		b.WriteString("_No open circles right now — create the first one._\n")
	}

	b.WriteString("\n## 🔵 Active circles\n\n")
	active := 0
	circles.Iterate("", "", func(key string, value any) bool {
		c := value.(*Circle)
		if c.status == StatusActive {
			active++
			if active <= 20 {
				recipient := c.members[circlelogic.RecipientIndex(c.round, len(c.members))]
				b.WriteString(ufmt.Sprintf("- [%s](%s) — round %d/%d · next pot %s to %s · deadline %s\n",
					sanitize.InlineText(c.name), circleURL(c.id),
					c.round+1, len(c.members),
					circlelogic.FormatUgnot(circlelogic.PotAmount(c.contribution, len(c.members))),
					circlelogic.ShortAddress(recipient),
					c.roundEndsAt.Format("2006-01-02 15:04")+" UTC"))
			}
		}
		return false
	})
	if active == 0 {
		b.WriteString("_No active circles yet._\n")
	}
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# 🍄 %s\n\n", sanitize.InlineText(c.name)))
	b.WriteString(ufmt.Sprintf("**Status:** %s\n\n", statusName(c.status)))
	b.WriteString(ufmt.Sprintf("- Contribution: **%s** per member per round\n", circlelogic.FormatUgnot(c.contribution)))
	b.WriteString(ufmt.Sprintf("- Pot per round: **%s**\n", circlelogic.FormatUgnot(circlelogic.PotAmount(c.contribution, c.memberCap))))
	b.WriteString(ufmt.Sprintf("- Members: %d/%d · Round length: %s\n", len(c.members), c.memberCap, c.roundDur.String()))
	b.WriteString(ufmt.Sprintf("- Creator: [%s](%s)\n", circlelogic.ShortAddress(c.creator), saverURL(c.creator)))

	if c.status == StatusActive {
		recipient := c.members[circlelogic.RecipientIndex(c.round, len(c.members))]
		remaining := c.roundEndsAt.Sub(time.Now())
		if remaining < 0 {
			remaining = 0
		}
		b.WriteString(ufmt.Sprintf("- Round: **%d of %d** · Next pot to [%s](%s)\n",
			c.round+1, len(c.members), circlelogic.ShortAddress(recipient), saverURL(recipient)))
		b.WriteString(ufmt.Sprintf("- Collected this round: %s · Deadline: %s (%s left)\n",
			circlelogic.FormatUgnot(c.collected),
			c.roundEndsAt.Format("2006-01-02 15:04")+" UTC", remaining.String()))
		b.WriteString(ufmt.Sprintf("- Relief pool: %s\n", circlelogic.FormatUgnot(c.reliefPool)))
	}
	if c.status == StatusCompleted {
		b.WriteString(ufmt.Sprintf("- Pots paid: %d · Total paid out: %s\n", c.potsPaid, circlelogic.FormatUgnot(c.paidOut)))
	}

	b.WriteString("\n## Members (payout order)\n\n")
	b.WriteString("| # | Saver | This round | Arrears | Owed | Bond held | Defaults |\n")
	b.WriteString("|---|-------|-----------|---------|------|-----------|----------|\n")
	for i, m := range c.members {
		paidMark := "—"
		if c.status == StatusActive {
			if c.paid[i] {
				paidMark = "✅ paid"
			} else {
				paidMark = "⏳ waiting"
			}
		} else if c.status == StatusOpen {
			paidMark = "✅ prepaid"
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %s | %s | %s | %s | %d |\n",
			i+1, circlelogic.ShortAddress(m), saverURL(m), paidMark,
			circlelogic.FormatUgnot(c.arrears[i]),
			circlelogic.FormatUgnot(c.owed[i]),
			circlelogic.FormatUgnot(c.bond[i]),
			c.defaults[i]))
	}

	b.WriteString("\n## Actions\n\n")
	idArg := "id=" + strconv.Itoa(c.id)
	switch c.status {
	case StatusOpen:
		b.WriteString(ufmt.Sprintf("- [Join this circle](%s) — attach %s (first round + bond)\n",
			actionURL("Join", idArg), circlelogic.FormatUgnot(circlelogic.JoinCost(c.contribution))))
		b.WriteString(ufmt.Sprintf("- [Leave](%s) (members, before start) · [Cancel](%s) (creator only)\n",
			actionURL("Leave", idArg), actionURL("CancelCircle", idArg)))
	case StatusActive:
		b.WriteString(ufmt.Sprintf("- [Contribute %s](%s)\n",
			circlelogic.FormatUgnot(c.contribution), actionURL("Contribute", idArg)))
		b.WriteString(ufmt.Sprintf("- [Catch up arrears](%s) · [Close round](%s) (anyone, after the deadline)\n",
			actionURL("CatchUp", idArg), actionURL("CloseRound", idArg)))
	}
	b.WriteString(ufmt.Sprintf("\n[← All circles](%s)\n", BaseURL))
	return b.String()
}

func renderSaver(addr address) string {
	s := peekStats(addr)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Saver %s\n\n", circlelogic.ShortAddress(addr)))
	b.WriteString(ufmt.Sprintf("- Circles joined: %d · completed: %d\n", s.joined, s.completed))
	b.WriteString(ufmt.Sprintf("- Rounds paid on time: %d · defaults: %d\n", s.paid, s.defaulted))
	b.WriteString(ufmt.Sprintf("- Total received: %s\n", circlelogic.FormatUgnot(s.received)))

	b.WriteString("\n## Circles\n\n")
	found := 0
	circles.Iterate("", "", func(key string, value any) bool {
		c := value.(*Circle)
		if c.memberIndex(addr) >= 0 {
			found++
			b.WriteString(ufmt.Sprintf("- [%s](%s) — %s\n",
				sanitize.InlineText(c.name), circleURL(c.id), statusName(c.status)))
		}
		return false
	})
	if found == 0 {
		b.WriteString("_Not in any circle yet._\n")
	}
	b.WriteString(ufmt.Sprintf("\n[← All circles](%s)\n", BaseURL))
	return b.String()
}

func renderLeaderboard() string {
	type row struct {
		addr address
		s    *SaverStats
	}
	var rows []row
	savers.Iterate("", "", func(key string, value any) bool {
		rows = append(rows, row{address(key), value.(*SaverStats)})
		return false
	})
	// Insertion sort: most completions, then fewest defaults, then most received.
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0; j-- {
			a, bb := rows[j-1], rows[j]
			less := bb.s.completed > a.s.completed ||
				(bb.s.completed == a.s.completed && bb.s.defaulted < a.s.defaulted) ||
				(bb.s.completed == a.s.completed && bb.s.defaulted == a.s.defaulted && bb.s.received > a.s.received)
			if !less {
				break
			}
			rows[j-1], rows[j] = bb, a
		}
	}

	var b strings.Builder
	b.WriteString("# 🏆 Most reliable savers\n\n")
	if len(rows) == 0 {
		b.WriteString("_No savers yet._\n")
		return b.String()
	}
	b.WriteString("| # | Saver | Completed | On-time | Defaults | Received |\n")
	b.WriteString("|---|-------|-----------|---------|----------|----------|\n")
	for i, r := range rows {
		if i >= 20 {
			break
		}
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %d | %d | %d | %s |\n",
			i+1, circlelogic.ShortAddress(r.addr), saverURL(r.addr),
			r.s.completed, r.s.paid, r.s.defaulted, circlelogic.FormatUgnot(r.s.received)))
	}
	b.WriteString(ufmt.Sprintf("\n[← All circles](%s)\n", BaseURL))
	return b.String()
}

func renderHow() string {
	return `# How Tavern Circles work

A **rotating savings circle** (ROSCA) is one of the oldest savings
technologies on Earth — arisan in Indonesia, tandas in Mexico, chit funds
in India, susus in West Africa. A small group saves together: every
round, each member contributes the same amount, and one member takes the
whole pot. Over as many rounds as there are members, everyone pays in
the same total and receives the pot exactly once.

## The flow

1. **Create** a circle: name, contribution per round, member count
   (3–20), round length (1 hour – 30 days).
2. **Join** by attaching twice the contribution: your first round's
   contribution plus a **security bond** of the same size.
3. When the circle fills, it starts. The prepaid first pot pays out to
   member #1 (the creator — the traditional host privilege, stated
   openly), and round 2 begins.
4. **Contribute** each round before the deadline. When the last member
   pays, the pot pays out immediately to that round's recipient, in join
   order.
5. After the final pot, bonds are returned and the circle completes.

## What if someone doesn't pay?

That is the classic ROSCA failure — especially the early recipient who
already got their pot. Tavern Circles handles it three ways:

- **Bond:** every member's bond is slashed to cover arrears before
  anyone else loses money.
- **Penalty:** late arrears carry a 10% penalty into a relief pool that
  tops up short pots, so punctual members are compensated first.
- **Reputation:** every default is recorded on the saver's public
  profile and the leaderboard, across all circles.

Anyone can call **CloseRound** after a deadline: the recipient gets what
was collected (topped up from the relief pool), defaulters owe arrears,
and the shortfall is recorded as owed to the recipient until catch-ups
or bond slashes settle it.

## Safety

All funds are held by the realm and move only by these rules. There is
no admin key, no upgrade path, and no fee extraction — the deployer
cannot touch escrowed funds. Payments must be exact ugnot amounts from
direct user calls; anything else is rejected.
`
}
