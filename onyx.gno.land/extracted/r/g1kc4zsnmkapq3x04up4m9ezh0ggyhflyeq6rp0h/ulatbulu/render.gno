package ulatbulu

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the realm's markdown UI.
//
//	""            circle list + how arisan works here
//	"circle/<id>" circle detail: members, order, rounds, ledger
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "circle/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "circle/"))
		if err != nil {
			return "# ulat bulu\n\nUnknown circle.\n"
		}
		for _, c := range circles {
			if c.ID == id {
				return renderCircle(c)
			}
		}
		return "# ulat bulu\n\nUnknown circle.\n"
	}
	return "# ulat bulu\n\nUnknown page.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# ulat bulu — arisan on-chain\n\n")
	b.WriteString("Arisan is a rotating savings circle: every member contributes a fixed " +
		"amount each round, and one member receives the whole pot in turn until " +
		"everyone has received. Here the payout order is locked by a hash " +
		"commitment before members join, contributions and payouts are handled " +
		"by the realm (never by an organizer holding funds), late members are " +
		"covered by their own collateral and get a public strike, and the full " +
		"history is readable below.\n\n")
	b.WriteString("## Circles\n\n")
	if len(circles) == 0 {
		b.WriteString("_No circles yet. Create one with `CreateCircle` (Actions tab): " +
			"pick a secret salt, pass `sha256(salt)` as hex, and reveal the salt in " +
			"`Start` once members have joined._\n")
	}
	for _, c := range circles {
		b.WriteString(ufmt.Sprintf("- [Circle #%d: %s](circle/%d) — %s, %d%s/round, %d/%d members\n",
			c.ID, sanitize.InlineText(c.Name), c.ID, c.Status,
			c.Contribution, denom, len(c.activeMembers()), c.Capacity))
	}
	b.WriteString("\n## How to join\n\n" +
		"1. `Join(circleID)` with exactly 1x the contribution attached as payment — " +
		"that locks your collateral.\n" +
		"2. Each round, `Pay(circleID)` with exactly 1x the contribution. The payment " +
		"that completes the pot triggers the payout automatically.\n" +
		"3. Miss a round past its block deadline and anyone can `CloseRound`: your " +
		"collateral covers you, you get a strike, and `TopUpCollateral` refills it. " +
		"Two strikes before your payout turn expel you.\n" +
		"4. When the circle completes, `ClaimCollateral(circleID)` returns what is " +
		"left of your collateral.\n")
	return b.String()
}

func renderCircle(c *Circle) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Circle #%d: %s\n\n", c.ID, sanitize.InlineText(c.Name)))
	b.WriteString(ufmt.Sprintf("- Status: **%s**\n", c.Status))
	b.WriteString(ufmt.Sprintf("- Organizer: `%s`\n", c.Organizer))
	b.WriteString(ufmt.Sprintf("- Contribution: %d%s per member per round\n", c.Contribution, denom))
	b.WriteString(ufmt.Sprintf("- Capacity: %d members, round length %d blocks\n", c.Capacity, c.RoundBlocks))
	b.WriteString(ufmt.Sprintf("- Order commitment (sha256 of salt, locked at creation): `%s`\n", c.SaltHash))
	if c.Salt != "" {
		b.WriteString(ufmt.Sprintf("- Revealed salt: `%s` — recompute the order yourself: "+
			"sort members by sha256(salt || address)\n", sanitize.InlineText(c.Salt)))
	}
	if c.Status == StatusActive {
		b.WriteString(ufmt.Sprintf("- Current round: %d, recipient `%s`, collected %d%s, deadline block %d\n",
			c.Round, c.recipient(), c.Collected, denom, c.Deadline))
	}
	b.WriteString(ufmt.Sprintf("- Custody: %d%s held (collateral + current round), %d%s in / %d%s out total\n\n",
		c.CustodyHeld(), denom, c.TotalIn, denom, c.TotalOut, denom))

	b.WriteString("## Members\n\n")
	b.WriteString("| Member | Collateral | Strikes | Received pot | Status |\n|---|---|---|---|---|\n")
	for _, m := range c.Members {
		st := "active"
		if m.Expelled {
			st = "expelled"
		}
		recv := "no"
		if m.Received {
			recv = "yes"
		}
		b.WriteString(ufmt.Sprintf("| `%s` | %d%s | %d | %s | %s |\n",
			m.Addr, m.Collateral, denom, m.Strikes, recv, st))
	}

	if len(c.Order) > 0 {
		b.WriteString("\n## Payout order (locked)\n\n")
		for i, a := range c.Order {
			m := c.member(a)
			mark := ""
			if m != nil && m.Received {
				mark = " — paid"
			}
			if m != nil && m.Expelled {
				mark = " — expelled"
			}
			b.WriteString(ufmt.Sprintf("%d. `%s`%s\n", i+1, a, mark))
		}
	}

	if len(c.Rounds) > 0 {
		b.WriteString("\n## Rounds\n\n")
		b.WriteString("| Round | Recipient | Status | Pot |\n|---|---|---|---|\n")
		for _, r := range c.Rounds {
			b.WriteString(ufmt.Sprintf("| %d | `%s` | %s | %d%s |\n",
				r.N, r.Recipient, r.Status, r.Payout, denom))
		}
	}

	open := false
	for _, d := range c.Debts {
		if !d.Settled && d.Amount > 0 {
			if !open {
				b.WriteString("\n## Open debts\n\n")
				open = true
			}
			b.WriteString(ufmt.Sprintf("- `%s` owes %d%s to `%s`\n", d.From, d.Amount, denom, d.To))
		}
	}

	b.WriteString("\n## Ledger\n\n")
	for _, e := range c.Ledger {
		b.WriteString("- " + e + "\n")
	}
	return b.String()
}
