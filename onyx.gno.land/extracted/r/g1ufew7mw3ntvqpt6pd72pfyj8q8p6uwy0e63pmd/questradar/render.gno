package questradar

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render draws the quest board for gnoweb: open quests first (the ones a
// worker can take right now), then in-progress, then finished history.
func Render(path string) string {
	var b strings.Builder
	total, paid := Stats()
	b.WriteString("# QuestRadar\n\n")
	b.WriteString("On-chain bounty board: rewards are escrowed in this realm, ")
	b.WriteString("proof is public, reputation is earned by completed quests.\n\n")
	b.WriteString("Quests posted: " + strconv.Itoa(int(total)) +
		" · Paid out to workers: " + formatGNOT(paid) + " GNOT\n")

	writeSection(&b, "## Open quests", StatusOpen)
	writeSection(&b, "## In progress", StatusClaimed, StatusSubmitted)
	writeSection(&b, "## Finished", StatusPaid, StatusCancelled, StatusExpired)

	b.WriteString("\n---\nPost a quest with `PostQuest` (attach the reward in ugnot), ")
	b.WriteString("take one with `ClaimQuest`, deliver with `SubmitProof`, ")
	b.WriteString("get paid when the poster calls `ApproveAndPay`.\n")
	return b.String()
}

func writeSection(b *strings.Builder, title string, statuses ...QuestStatus) {
	b.WriteString("\n" + title + "\n\n")
	shown := 0
	for id := int64(0); id < nextID; id++ {
		q := getQuest(id)
		if q == nil || !hasStatus(q.Status, statuses) {
			continue
		}
		shown++
		b.WriteString("- **#" + strconv.Itoa(int(q.ID)) + " " + sanitize.InlineText(q.Title) + "** — " +
			formatGNOT(q.RewardUgnot) + " GNOT · " + q.Status.String() +
			" · poster `" + shortAddr(q.Poster) + "`")
		if q.Claimer != "" {
			b.WriteString(" · worker `" + shortAddr(q.Claimer) + "`" +
				" (reputation " + strconv.Itoa(int(ReputationOf(q.Claimer))) + ")")
		}
		b.WriteString(" · deadline " + q.Deadline.Format("2006-01-02 15:04 UTC") + "\n")
		if q.Description != "" {
			b.WriteString("  " + sanitize.InlineText(q.Description) + "\n")
		}
		if q.ProofURL != "" {
			b.WriteString("  Proof: " + sanitize.InlineText(q.ProofURL) + "\n")
		}
	}
	if shown == 0 {
		b.WriteString("_None yet._\n")
	}
}

func hasStatus(s QuestStatus, list []QuestStatus) bool {
	for _, x := range list {
		if s == x {
			return true
		}
	}
	return false
}

// formatGNOT renders ugnot as a decimal GNOT string without floats.
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.Itoa(int(whole))
	}
	fs := strconv.Itoa(int(frac + 1000000))[1:] // zero-pad to 6 digits
	fs = strings.TrimRight(fs, "0")
	return strconv.Itoa(int(whole)) + "." + fs
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
