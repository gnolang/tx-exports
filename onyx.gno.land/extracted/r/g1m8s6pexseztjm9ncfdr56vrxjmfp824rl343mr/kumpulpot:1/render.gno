package kumpulpot

import (
	"strconv"
	"strings"
)

// Render serves the gnoweb pages for this realm:
//
//	""            pot list (newest first) + how it works
//	"pot/<id>"    one pot: progress, pledgers, settlement state
//	"leaderboard" top pledgers across all pots
//	"help"        usage: functions, gnokey examples, rules
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "pot/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "pot/"))
		if err != nil || id < 1 || id > len(pots) {
			return "# Pot not found\n\nNo pot with that ID. [Back to all pots](:)\n"
		}
		return renderPot(pots[id-1])
	default:
		return "# Not found\n\n[Back to all pots](:)\n"
	}
}

func renderHome() string {
	out := "# 🍲 KumpulPot\n\n"
	out += "**Community group-funding escrow on Gno.land.** Gather small pledges toward one shared goal — all-or-nothing: if the goal is met by the deadline the beneficiary claims the pot; if it is missed, every pledger takes their money back. No admin, no fees, no trust required.\n\n"
	out += "[🏆 Leaderboard](:leaderboard) · [❓ How it works](:help)\n\n"

	if len(pots) == 0 {
		out += "No pots yet. Create the first one from the **Actions** tab (`CreatePot`).\n"
		return out
	}

	out += "## Pots\n\n"
	out += "| # | Pot | Progress | Raised / Goal (GNOT) | Deadline | Status |\n"
	out += "|---|---|---|---|---|---|\n"
	shown := 0
	for i := len(pots) - 1; i >= 0 && shown < maxPotsListed; i-- {
		p := pots[i]
		out += "| " + strconv.Itoa(p.id) +
			" | [" + escapeMD(p.title) + "](:pot/" + strconv.Itoa(p.id) + ")" +
			" | " + progressBar(p.raised, p.goal) +
			" | " + formatGNOT(p.raised) + " / " + formatGNOT(p.goal) +
			" | " + deadlineStr(p.deadline) +
			" | " + p.status() + " |\n"
		shown++
	}
	if len(pots) > shown {
		out += "\n_Showing the " + strconv.Itoa(shown) + " newest of " + strconv.Itoa(len(pots)) + " pots._\n"
	}
	out += "\n## Start a pot\n\nUse the **Actions** tab above and call `CreatePot` with a title, beneficiary address, goal in ugnot (1 GNOT = 1000000 ugnot) and a deadline (unix seconds). Then share the pot page — anyone can `Pledge` with attached ugnot.\n"
	return out
}

func renderPot(p *Pot) string {
	out := "# 🍲 " + escapeMD(p.title) + "\n\n"
	if p.description != "" {
		out += escapeMD(p.description) + "\n\n"
	}
	out += progressBar(p.raised, p.goal) + "\n\n"
	out += "| | |\n|---|---|\n"
	out += "| Status | **" + p.status() + "** |\n"
	out += "| Raised | " + formatGNOT(p.raised) + " GNOT (" + strconv.FormatInt(p.raised, 10) + " ugnot) |\n"
	out += "| Goal | " + formatGNOT(p.goal) + " GNOT (" + strconv.FormatInt(p.goal, 10) + " ugnot) |\n"
	out += "| Deadline | " + deadlineStr(p.deadline) + " |\n"
	out += "| Beneficiary | `" + p.beneficiary.String() + "` |\n"
	out += "| Creator | `" + p.creator.String() + "` |\n"
	out += "| Pledgers | " + strconv.Itoa(len(p.pledges)) + " |\n\n"

	switch p.status() {
	case "open":
		out += "This pot is **open**. Pledge from the **Actions** tab with `Pledge(" + strconv.Itoa(p.id) + ")` and ugnot attached. Pledges are capped at the remaining goal — any excess comes straight back.\n\n"
	case "goal-met":
		out += "🎉 Goal reached! The beneficiary can claim after the deadline.\n\n"
	case "claimable":
		out += "🎉 Goal met and deadline passed. The beneficiary can now call `Claim(" + strconv.Itoa(p.id) + ")`.\n\n"
	case "claimed":
		out += "✅ Claimed by the beneficiary. Thank you to everyone who pledged!\n\n"
	case "refundable":
		out += "The goal was missed, so pledges are refundable: each pledger calls `Refund(" + strconv.Itoa(p.id) + ")` to take their own money back.\n\n"
	case "refunded":
		out += "The goal was missed and every pledge has been refunded. This pot is settled.\n\n"
	case "cancelled":
		out += "This pot was cancelled by its creator before any pledge.\n\n"
	}

	if len(p.pledges) > 0 {
		out += "## Pledgers\n\n| Pledger | Pledged (GNOT) | Refunded |\n|---|---|---|\n"
		for _, pl := range sortedPledges(p.pledges) {
			ref := "—"
			if pl.refunded {
				ref = "yes"
			}
			out += "| `" + pl.pledger.String() + "` | " + formatGNOT(pl.amount) + " | " + ref + " |\n"
		}
		out += "\n"
	}
	out += "[← All pots](:) · [🏆 Leaderboard](:leaderboard)\n"
	return out
}

// sortedPledges returns pledges largest-first (insertion sort on a
// copy; pledge lists are small and this keeps ordering deterministic).
func sortedPledges(in []pledge) []pledge {
	out := make([]pledge, len(in))
	copy(out, in)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].amount > out[j-1].amount; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

type leaderEntry struct {
	addr  address
	total int64 // ugnot pledged across all pots (refunds excluded)
	pots  int   // number of pots contributed to
}

func renderLeaderboard() string {
	out := "# 🏆 Top pledgers\n\n"
	out += "Ranked by total ugnot currently pledged across all pots (refunded pledges and claimed pots no longer count).\n\n"

	entries := leaderboard()
	if len(entries) == 0 {
		out += "No pledges yet — be the first name on the board. [← All pots](:)\n"
		return out
	}
	out += "| Rank | Pledger | Total pledged (GNOT) | Pots |\n|---|---|---|---|\n"
	for i, e := range entries {
		out += "| " + strconv.Itoa(i+1) + " | `" + e.addr.String() + "` | " + formatGNOT(e.total) + " | " + strconv.Itoa(e.pots) + " |\n"
	}
	out += "\n[← All pots](:)\n"
	return out
}

// leaderboard aggregates live pledges per address across all pots.
// Claimed pots are excluded: their pledges were paid out to the
// beneficiary and are no longer escrowed.
func leaderboard() []leaderEntry {
	var entries []leaderEntry
	for _, p := range pots {
		if p.claimed {
			continue
		}
		for _, pl := range p.pledges {
			if pl.refunded || pl.amount <= 0 {
				continue
			}
			found := false
			for i := range entries {
				if entries[i].addr == pl.pledger {
					entries[i].total += pl.amount
					entries[i].pots++
					found = true
					break
				}
			}
			if !found {
				entries = append(entries, leaderEntry{addr: pl.pledger, total: pl.amount, pots: 1})
			}
		}
	}
	// Largest first; ties broken by address for a stable order.
	for i := 1; i < len(entries); i++ {
		for j := i; j > 0 && (entries[j].total > entries[j-1].total ||
			(entries[j].total == entries[j-1].total && entries[j].addr.String() < entries[j-1].addr.String())); j-- {
			entries[j], entries[j-1] = entries[j-1], entries[j]
		}
	}
	if len(entries) > maxLeaderboard {
		entries = entries[:maxLeaderboard]
	}
	return entries
}

func renderHelp() string {
	return `# ❓ How KumpulPot works

KumpulPot is an **all-or-nothing group-funding escrow**. Money pledged to a pot can leave the realm in exactly two ways, decided by the deadline:

1. **Goal met** → the beneficiary calls ` + "`Claim(potID)`" + ` after the deadline and receives everything raised.
2. **Goal missed** → each pledger calls ` + "`Refund(potID)`" + ` after the deadline and receives their own pledge back.

## Functions

| Function | Who | What |
|---|---|---|
| ` + "`CreatePot(title, description, beneficiary, goalUgnot, deadlineUnix)`" + ` | anyone | Open a pot; returns its ID |
| ` + "`Pledge(potID)`" + ` + ugnot attached | anyone | Pledge into an open pot (capped at the remaining goal, excess returned instantly) |
| ` + "`Claim(potID)`" + ` | beneficiary | After the deadline, if the goal was met |
| ` + "`Refund(potID)`" + ` | each pledger | After the deadline, if the goal was missed |
| ` + "`CancelPot(potID)`" + ` | creator | Only before the first pledge |
| ` + "`PotCount()` / `Status(id)` / `PledgeOf(id, addr)` / `PotInfo(id)`" + ` | anyone | Read-only views |

Amounts are in **ugnot** (1 GNOT = 1,000,000 ugnot). Deadlines are unix seconds (UTC).

## Example (gnokey, testnet)

` + "```" + `
# create a pot: 5 GNOT goal, deadline = unix time
gnokey maketx call -pkgpath <this realm> -func CreatePot \
  -args "Community garden tools" -args "Shared tools for the RT garden" \
  -args <beneficiary g1 address> -args 5000000 -args <deadline unix> ...

# pledge 1 GNOT into pot 1
gnokey maketx call -pkgpath <this realm> -func Pledge -args 1 \
  -send 1000000ugnot ...

# after the deadline: beneficiary claims, or pledgers refund
gnokey maketx call -pkgpath <this realm> -func Claim -args 1 ...
` + "```" + `

## Safety properties

- Pledges only from direct user calls, only in ugnot — foreign coins can never be trapped here.
- A pot can never hold more than its goal; over-pledges bounce back in the same transaction.
- No admin key, no fees, no pause switch. Once a pot has pledges, only Claim/Refund can settle it.
- Refunds are pull-based, so nobody's refund depends on anyone else.

[← All pots](:) · [🏆 Leaderboard](:leaderboard)
`
}

// escapeMD neutralises markdown control characters in user text so
// pot titles cannot break the rendered tables.
func escapeMD(s string) string {
	s = strings.ReplaceAll(s, "|", "¦")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	return s
}
