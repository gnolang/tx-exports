package emberguild

import (
	"strconv"
	"strings"

	"gno.land/p/nym-emberguild001/guildrules"
)

const realmLink = "/r/nym-emberguild001/emberguild"

// Render serves both rich gnoweb Markdown views and a structured JSON state API.
func Render(path string) string {
	if path == "api/state" {
		return renderJSONState()
	}
	if strings.HasPrefix(path, "quest/") {
		idStr := strings.TrimPrefix(path, "quest/")
		id, err := strconv.ParseUint(idStr, 10, 64)
		if err != nil {
			return "# 400 Invalid Quest ID"
		}
		return renderQuestDetail(id)
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# EmberGuild — On-Chain Bounty Escrow & Artisan Ledger\n\n")
	b.WriteString("> Trustless GNOT milestone escrow, verifiable builder reputation, and AI Barkeep MCP workspace on **Gno.land Onyx (`onyx-1`)**.\n\n")
	b.WriteString("### Quick Actions\n")
	b.WriteString("- [[Enlist Profile]](" + realmLink + "$help&func=EnlistProfile) · ")
	b.WriteString("[[Post Escrowed Quest]](" + realmLink + "$help&func=PostQuest) · ")
	b.WriteString("[[Toast an Artisan]](" + realmLink + "$help&func=ToastRound) · ")
	b.WriteString("[[Live JSON API]](" + realmLink + ":api/state)\n\n")

	b.WriteString("### Guild Treasury Metrics\n")
	b.WriteString("| Active Escrow | Total Settled | Hearth Fee Pool (2%) | Tavern Toast Tips | Quests |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- |\n")
	b.WriteString("| " + guildrules.FormatGnot(totalEscrowed) + " | " + guildrules.FormatGnot(totalSettled) +
		" | " + guildrules.FormatGnot(hearthTreasury) + " | " + guildrules.FormatGnot(totalToastTips) +
		" | " + strconv.Itoa(len(quests)) + " |\n\n")

	b.WriteString("## Quest Board\n")
	if len(quests) == 0 {
		b.WriteString("_No quests posted yet. Pull up a stool and post the first bounty!_\n\n")
	} else {
		b.WriteString("| ID | Title | Category | Escrow | Status | Patron | Hunter |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
		for i := len(quests) - 1; i >= 0; i-- {
			q := quests[i]
			idS := strconv.FormatUint(q.ID, 10)
			hS := "-"
			if q.Hunter != "" {
				hS = getOrCreateProfile(q.Hunter).Handle
			}
			b.WriteString("| [#" + idS + "](" + realmLink + ":quest/" + idS + ") | " +
				guildrules.EscapeMD(q.Title) + " | `" + q.Category + "` | **" +
				guildrules.FormatGnot(q.RewardUgnot) + "** | `" + q.Status + "` | " +
				guildrules.EscapeMD(getOrCreateProfile(q.Patron).Handle) + " | " +
				guildrules.EscapeMD(hS) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Artisan Honor Roll\n")
	if len(profiles) == 0 {
		b.WriteString("_No artisans enlisted yet._\n\n")
	} else {
		b.WriteString("| Handle | Rank | Specialty | Completed | Earned | Tips |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
		for _, p := range profiles {
			tier := profileTier(p)
			b.WriteString("| **" + guildrules.EscapeMD(p.Handle) + "** | `" + guildrules.RenderBadge(tier) + "` | " +
				guildrules.EscapeMD(p.Specialty) + " | " + strconv.Itoa(p.QuestsCompleted) + " | " +
				guildrules.FormatGnot(p.EarnedUgnot) + " | " + guildrules.FormatGnot(p.TipsReceived) + " |\n")
		}
		b.WriteString("\n")
	}

	if len(toasts) > 0 {
		b.WriteString("## Recent Hearth Toasts\n")
		for i := len(toasts) - 1; i >= 0 && i >= len(toasts)-6; i-- {
			t := toasts[i]
			b.WriteString("- **" + guildrules.EscapeMD(getOrCreateProfile(t.Sender).Handle) + "** toasted **" +
				guildrules.EscapeMD(getOrCreateProfile(t.Recipient).Handle) + "** (" +
				guildrules.FormatGnot(t.Amount) + "): _\"" + guildrules.EscapeMD(t.Message) + "\"_\n")
		}
	}
	return b.String()
}
