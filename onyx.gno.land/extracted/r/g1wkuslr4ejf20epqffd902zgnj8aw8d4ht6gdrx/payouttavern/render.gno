package payouttavern

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render serves the tavern on gnoweb:
//   - "" or "/"       board + stats
//   - "bounty/<id>"   one bounty with its milestones
//   - "leaderboard"   hunter reputation ranking
//   - "help"          how it works + gnokey commands
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderBoard()
	case path == "leaderboard":
		return renderLeaderboard()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "bounty/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "bounty/"), 10, 64)
		if err != nil {
			return "# Payout Tavern\n\nBad bounty id.\n"
		}
		b, ok := bounties[id]
		if !ok {
			return "# Payout Tavern\n\nBounty not found.\n"
		}
		return renderBounty(b)
	default:
		return "# Payout Tavern\n\nUnknown page. Try `/`, `/leaderboard`, `/help`.\n"
	}
}

func renderBoard() string {
	s := boardStats()
	out := "# 🍺 Payout Tavern\n\n"
	out += "**Milestone escrow for creator bounties on Gno.land.** " +
		"A poster locks ugnot across weighted milestones, a hunter submits proof " +
		"per milestone, the poster scores it 0-100, and the realm pays " +
		"score% — split with a collaborator if set. Silent poster? " +
		"Auto-release pays in full after the review window. " +
		"Every payout writes portable on-chain reputation.\n\n"
	out += "| Bounties | Open | Claimed | Done | Locked escrow | Paid out | Refunded | Hunters ranked |\n"
	out += "|---|---|---|---|---|---|---|---|\n"
	out += "| " + u64(s.Total) + " | " + u64(s.Open) + " | " + u64(s.Claimed) +
		" | " + u64(s.Done) + " | " + gnot(s.Locked) + " | " + gnot(s.PaidOut) +
		" | " + gnot(s.Refunded) + " | " + u64(s.Hunters) + " |\n\n"

	if s.Total == 0 {
		out += "_No bounties yet. Post the first round — see `/help`._\n"
		return out
	}
	out += "## Board\n\n"
	out += "| # | Bounty | Total | Locked | Milestones | Status |\n|---|---|---|---|---|---|\n"
	for id := uint64(1); id < nextID; id++ {
		b, ok := bounties[id]
		if !ok {
			continue
		}
		out += "| " + u64(b.ID) + " | " + esc(b.Title) + " | " + gnot(b.Total) +
			" | " + gnot(b.Locked) + " | " + strconv.Itoa(b.Current) + "/" +
			strconv.Itoa(len(b.Milestones)) + " settled | " + StatusName(b.Status) + " |\n"
	}
	out += "\nOpen `bounty/<id>` for milestones and proofs, `leaderboard` for hunter reputation, `help` to play.\n"
	return out
}

func renderBounty(b *Bounty) string {
	out := "# 🍺 " + sanitize.InlineText(b.Title) + "\n\n"
	if b.Brief != "" {
		out += sanitize.Block(b.Brief) + "\n\n"
	}
	out += "| | |\n|---|---|\n"
	out += "| Bounty | #" + u64(b.ID) + " (" + StatusName(b.Status) + ") |\n"
	out += "| Poster | `" + b.Poster.String() + "` |\n"
	if b.Hunter.String() != "" {
		out += "| Hunter | `" + b.Hunter.String() + "` |\n"
	}
	if b.CollabBps > 0 {
		out += "| Collaborator | `" + b.Collaborator.String() + "` (" +
			strconv.Itoa(b.CollabBps/100) + "% of payouts) |\n"
	}
	out += "| Total escrow | " + gnot(b.Total) + " |\n"
	out += "| Still locked | " + gnot(b.Locked) + " |\n"
	out += "| Work deadline | block " + i64(b.Deadline) + " |\n"
	out += "| Review window | " + i64(b.ReviewWindow) + " blocks |\n\n"
	out += "## Milestones\n\n"
	out += "| # | Milestone | Weight | Amount | Status | Rounds | Score | Proof |\n"
	out += "|---|---|---|---|---|---|---|---|\n"
	for i, m := range b.Milestones {
		score := "—"
		if m.Score >= 0 {
			score = strconv.Itoa(m.Score)
		}
		proof := "—"
		if m.Proof != "" {
			proof = esc(m.Proof)
		}
		marker := ""
		if i == b.Current && b.Status == StatusClaimed {
			marker = " ← active"
		}
		out += "| " + strconv.Itoa(i+1) + " | " + esc(m.Title) + marker +
			" | " + strconv.Itoa(m.Weight) + "% | " + gnot(m.Amount) +
			" | " + MilestoneStatusName(m.Status) + " | " + strconv.Itoa(m.Rounds) +
			"/" + strconv.Itoa(MaxRounds) + " | " + score + " | " + proof + " |\n"
	}
	out += "\nScoring: pass is " + strconv.Itoa(PassScore) + "+ and pays score% of the milestone; " +
		"the rest refunds to the poster. Below pass rejects the proof (max " +
		strconv.Itoa(MaxRounds) + " rounds, then refund). " +
		"No review within the window → anyone calls `AutoRelease` for full pay.\n"
	return out
}

func renderLeaderboard() string {
	out := "# 🏆 Payout Tavern Leaderboard\n\n"
	out += "Reputation is written by every settled milestone and readable by any realm via `ReputationOf` / `Leaderboard`.\n\n"
	if len(repOrder) == 0 {
		return out + "_No hunters ranked yet._\n"
	}
	// Same ordering as Leaderboard(), without needing a realm handle.
	rows := make([]Reputation, 0, len(repOrder))
	for _, a := range repOrder {
		rows = append(rows, *reps[a])
	}
	for i := 0; i < len(rows); i++ {
		for j := i + 1; j < len(rows); j++ {
			if rows[j].Points > rows[i].Points ||
				(rows[j].Points == rows[i].Points && rows[j].Earned > rows[i].Earned) {
				rows[i], rows[j] = rows[j], rows[i]
			}
		}
	}
	out += "| Rank | Hunter | Points | Earned | Milestones paid | Bounties done |\n"
	out += "|---|---|---|---|---|---|\n"
	for i, r := range rows {
		out += "| " + strconv.Itoa(i+1) + " | `" + r.Hunter.String() + "` | " +
			i64(r.Points) + " | " + gnot(r.Earned) + " | " +
			strconv.Itoa(r.MilestonesPaid) + " | " + strconv.Itoa(r.BountiesDone) + " |\n"
	}
	return out
}

func renderHelp() string {
	return "# 🍺 Payout Tavern — how it works\n\n" +
		"1. **Post** — `CreateBounty(title, brief, \"50,30,20\", \"Draft,Revision,Publish\", workBlocks, reviewBlocks)` " +
		"with the full reward sent as ugnot. It locks in milestone escrow.\n" +
		"2. **Claim** — `ClaimBounty(id)` as the hunter. Optionally `SetSplit(id, collaborator, bps)` " +
		"before the first proof (editor/thumbnail share, max 50%).\n" +
		"3. **Prove** — `SubmitProof(id, \"sha256:… or link\")` per milestone, in order.\n" +
		"4. **Score** — poster calls `Review(id, score)`. 60+ pays score% (split applied), remainder refunds. " +
		"Under 60 rejects; 3 rejections refund the milestone and move on.\n" +
		"5. **Silence pays** — no review inside the review window → anyone calls `AutoRelease(id)`, full milestone pays.\n" +
		"6. **Safety exits** — `CancelBounty(id)` refunds an unclaimed bounty; `ReclaimExpired(id)` refunds " +
		"remaining escrow after the work deadline when no proof is waiting.\n\n" +
		"Example (Onyx testnet):\n\n" +
		"```\n" +
		"gnokey maketx call -pkgpath <realm-path> -func CreateBounty \\\n" +
		"  -args \"Edit my launch clip\" -args \"30s vertical, captions\" \\\n" +
		"  -args \"50,30,20\" -args \"Draft,Revision,Publish\" \\\n" +
		"  -args 100000 -args 20000 -send 2000000ugnot \\\n" +
		"  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n" +
		"  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n" +
		"```\n"
}

// esc sanitizes user text for a markdown table cell (official sanitizer).
func esc(s string) string { return sanitize.TableCell(s) }

// gnot formats ugnot as a human amount.
func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return i64(whole) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return i64(whole) + "." + fs + " GNOT (" + i64(ugnot) + "ugnot)"
}

func i64(v int64) string  { return strconv.FormatInt(v, 10) }
func u64(v uint64) string { return strconv.FormatUint(v, 10) }
