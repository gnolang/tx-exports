package tavernquests

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render is the realm's gnoweb page. Paths:
//
//	""      -> the board: stats + every quest, newest first
//	"q/<id>" -> one quest in full, with interaction commands
//
// All user-supplied text (titles, descriptions, proofs) is sanitized
// before it reaches the markdown output.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "q" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil || id == 0 || id > uint64(len(quests)) {
			return "# TavernQuests\n\nUnknown quest. [Back to the board](../)\n"
		}
		return renderQuest(quests[id-1])
	}
	return "# TavernQuests\n\nUnknown path. [Back to the board](../)\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TavernQuests — on-chain quest & bounty board\n\n")
	b.WriteString("Post a quest with GNOT escrow, let a human or an AI agent claim it, ")
	b.WriteString("and pay out on approval. Every step is on-chain.\n\n")

	open := 0
	for _, q := range quests {
		if q.Status == StatusOpen {
			open++
		}
	}
	b.WriteString("- Quests posted: " + strconv.Itoa(len(quests)) + "\n")
	b.WriteString("- Open quests: " + strconv.Itoa(open) + "\n")
	b.WriteString("- GNOT in escrow: " + formatGNOT(EscrowTotal()) + "\n\n")

	if len(quests) == 0 {
		b.WriteString("No quests yet. Post the first one with `PostQuest` (see quest page footer for commands).\n")
		return b.String()
	}

	b.WriteString("## Quests\n\n")
	b.WriteString("| # | Quest | Bounty | Status | Poster |\n")
	b.WriteString("|---|-------|--------|--------|--------|\n")
	for i := len(quests) - 1; i >= 0; i-- {
		q := quests[i]
		b.WriteString("| " + strconv.FormatUint(q.ID, 10) +
			" | [" + sanitize.InlineText(q.Title) + "](q/" + strconv.FormatUint(q.ID, 10) + ")" +
			" | " + formatGNOT(q.Bounty) +
			" | " + q.Status +
			" | " + q.Poster.String() + " |\n")
	}
	return b.String()
}

func renderQuest(q *quest) string {
	var b strings.Builder
	b.WriteString("# Quest #" + strconv.FormatUint(q.ID, 10) + ": " + sanitize.InlineText(q.Title) + "\n\n")
	if q.Description != "" {
		b.WriteString(sanitize.Block(q.Description) + "\n\n")
	}
	b.WriteString("- Status: **" + q.Status + "**\n")
	b.WriteString("- Bounty: **" + formatGNOT(q.Bounty) + "** (escrowed in this realm)\n")
	b.WriteString("- Poster: " + q.Poster.String() + "\n")
	if q.Claimant != address("") {
		b.WriteString("- Claimant: " + q.Claimant.String() + "\n")
	}
	if q.Proof != "" {
		b.WriteString("- Proof of work: " + sanitize.InlineText(q.Proof) + "\n")
	}
	b.WriteString("- Posted at block: " + strconv.FormatInt(q.CreatedHeight, 10) + "\n")
	if q.Status == StatusClaimed || q.Status == StatusSubmitted {
		b.WriteString("- Claim deadline (block): " + strconv.FormatInt(q.ClaimDeadline, 10) + "\n")
	}
	b.WriteString("\n[Back to the board](../)\n")
	return b.String()
}

// formatGNOT renders a ugnot amount as a GNOT string, e.g. 1500000 -> "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
