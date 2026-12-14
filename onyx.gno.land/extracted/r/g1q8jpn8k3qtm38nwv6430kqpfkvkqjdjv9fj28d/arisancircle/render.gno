package arisancircle

import (
	"strconv"
	"strings"
)

// Render is the realm's web page (gnoweb). Paths:
//   - "" or "/"        — list of all circles
//   - "circle/<id>"    — one circle: members, round status, winners, payouts
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "circle" {
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 1 || id > len(circles) {
			return "# Arisan Circle\n\nCircle not found. [Back to all circles](/r/" +
				realmShortPath() + ")\n"
		}
		return renderCircle(circles[id-1])
	}
	return renderHome()
}

// realmShortPath strips the gno.land/r/ prefix for relative links.
func realmShortPath() string {
	return strings.TrimPrefix(RealmPath, "gno.land/r/")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Arisan Circle\n\n")
	b.WriteString("On-chain rotating savings circles (arisan) on Gno.land. ")
	b.WriteString("Members contribute the same amount each round; each round the ")
	b.WriteString("whole pot goes to one member by deterministic draw, and every ")
	b.WriteString("member wins exactly once. No organizer holds the money — the realm does.\n\n")
	b.WriteString("Realm balance held for pots in progress: **" +
		formatGnot(RealmBalance()) + " GNOT**\n\n")
	if len(circles) == 0 {
		b.WriteString("No circles yet. Create the first one from the Actions tab: ")
		b.WriteString("`CreateCircle(name, contributionUgnot, maxMembers)` ")
		b.WriteString("(1 GNOT = 1000000 ugnot).\n")
		return b.String()
	}
	b.WriteString("## Circles\n\n")
	b.WriteString("| # | Name | Status | Members | Contribution | Pot | Round |\n")
	b.WriteString("|---|------|--------|---------|--------------|-----|-------|\n")
	for _, c := range circles {
		b.WriteString("| " + strconv.Itoa(c.id) +
			" | [" + c.name + "](/r/" + realmShortPath() + ":circle/" + strconv.Itoa(c.id) + ")" +
			" | " + statusLabel(c.status) +
			" | " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) +
			" | " + formatGnot(c.contribution) + " GNOT" +
			" | " + formatGnot(c.pot()) + " GNOT" +
			" | " + roundLabel(c) + " |\n")
	}
	b.WriteString("\n## How to play\n\n")
	b.WriteString("1. Organizer: `CreateCircle(\"name\", 1000000, 5)` — 1 GNOT per round, up to 5 members.\n")
	b.WriteString("2. Members: `JoinCircle(id)` while the circle is open.\n")
	b.WriteString("3. Organizer: `StartCircle(id)` — locks membership and fixes the draw seed.\n")
	b.WriteString("4. Every member, every round: `Contribute(id)` with exactly the contribution attached (`-send`).\n")
	b.WriteString("5. Anyone: `DrawWinner(id)` once all paid — pot is paid to the round's winner.\n")
	b.WriteString("\nThe draw order is deterministic from the seed fixed at start: provably ")
	b.WriteString("unriggable after start, and computable by anyone. See the README for the honesty note.\n")
	return b.String()
}

func roundLabel(c *circle) string {
	if c.status == StatusOpen {
		return "-"
	}
	if c.status == StatusFinished {
		return strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(len(c.members)) + " done"
	}
	return strconv.Itoa(c.round) + "/" + strconv.Itoa(len(c.members))
}

func renderCircle(c *circle) string {
	var b strings.Builder
	b.WriteString("# Circle #" + strconv.Itoa(c.id) + " — " + c.name + "\n\n")
	b.WriteString("[All circles](/r/" + realmShortPath() + ")\n\n")
	b.WriteString("- **Status:** " + statusLabel(c.status) + "\n")
	b.WriteString("- **Organizer:** `" + string(c.creator) + "`\n")
	b.WriteString("- **Contribution:** " + formatGnot(c.contribution) + " GNOT per member per round (" +
		strconv.FormatInt(c.contribution, 10) + " ugnot)\n")
	b.WriteString("- **Pot per round:** " + formatGnot(c.pot()) + " GNOT\n")
	b.WriteString("- **Members:** " + strconv.Itoa(len(c.members)) + "/" + strconv.Itoa(c.maxMembers) + "\n")
	if c.status == StatusActive {
		b.WriteString("- **Current round:** " + roundLabel(c) + " — " +
			strconv.Itoa(c.paidCount()) + "/" + strconv.Itoa(len(c.members)) + " paid\n")
	}
	b.WriteString("\n## Members\n\n")
	b.WriteString("| # | Address | Paid this round | Already won |\n")
	b.WriteString("|---|---------|-----------------|-------------|\n")
	for i, m := range c.members {
		paid := "-"
		if c.status == StatusActive {
			if c.paid[i] {
				paid = "yes"
			} else {
				paid = "no"
			}
		}
		won := "no"
		if c.hasWon(m) {
			won = "yes"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(m) + "` | " + paid + " | " + won + " |\n")
	}
	b.WriteString("\n## Rounds\n\n")
	if len(c.winners) == 0 {
		b.WriteString("No rounds drawn yet.\n")
	} else {
		b.WriteString("| Round | Winner | Payout |\n")
		b.WriteString("|-------|--------|--------|\n")
		for i, w := range c.winners {
			b.WriteString("| " + strconv.Itoa(i+1) + " | `" + string(w) + "` | " +
				formatGnot(c.payouts[i]) + " GNOT |\n")
		}
	}
	if c.status == StatusOpen {
		b.WriteString("\nJoin from the Actions tab with `JoinCircle(" + strconv.Itoa(c.id) + ")`. ")
		b.WriteString("The organizer starts with `StartCircle(" + strconv.Itoa(c.id) + ")`.\n")
	}
	if c.status == StatusActive {
		b.WriteString("\nMembers contribute with `Contribute(" + strconv.Itoa(c.id) + ")` and `-send " +
			strconv.FormatInt(c.contribution, 10) + "ugnot`. ")
		b.WriteString("When everyone has paid, anyone can call `DrawWinner(" + strconv.Itoa(c.id) + ")`.\n")
	}
	return b.String()
}
