package questboard2

import (
	"strconv"
	"strings"
)

// Render is the quest board itself. gnoweb serves this markdown at
// /r/<deployer>/questboard2, with sub-pages at /r/<deployer>/questboard:quest/<id>.
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "quest" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# Gnome Tavern — Quest Board\n\nUnknown quest: `" + path + "`\n"
		}
		return renderQuest(id)
	}
	return "# Gnome Tavern — Quest Board\n\nUnknown page: `" + path + "`\n\n[Back to the board]()\n"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🍺 Gnome Tavern — Quest Board\n\n")
	b.WriteString("Welcome, traveler. Quests pinned to this board are stored **fully on-chain** ")
	b.WriteString("in the questboard realm. Post a quest, claim one, get it done.\n\n")

	open, claimed, done := 0, 0, 0
	for _, q := range quests {
		switch q.Status {
		case StatusOpen:
			open++
		case StatusClaimed:
			claimed++
		case StatusDone:
			done++
		}
	}
	b.WriteString("**Board:** " + strconv.Itoa(len(quests)) + " quests — " +
		strconv.Itoa(open) + " open · " +
		strconv.Itoa(claimed) + " claimed · " +
		strconv.Itoa(done) + " done\n\n")

	if len(quests) == 0 {
		b.WriteString("The board is empty. Be the first to pin a quest on it.\n")
		return b.String()
	}

	b.WriteString("## Open quests\n\n")
	writeQuestList(&b, StatusOpen)
	b.WriteString("\n## Claimed quests\n\n")
	writeQuestList(&b, StatusClaimed)
	b.WriteString("\n## Completed quests\n\n")
	writeQuestList(&b, StatusDone)
	b.WriteString("\n## Cancelled quests\n\n")
	writeQuestList(&b, StatusCancelled)

	b.WriteString("\n---\n\n")
	b.WriteString("Post your own quest with `PostQuest(title, desc)`, claim one with " +
		"`ClaimQuest(id)`, and mark it done with `CompleteQuest(id)` — see the " +
		"project README for copy-paste `gnokey` commands. To pin a quest with a " +
		"GNOT bounty held in escrow, use `PostQuestWithBounty(title, desc)` and " +
		"send the bounty with the call (`-send 100ugnot`): it is paid to the " +
		"adventurer on completion, or refunded to you if you cancel while the " +
		"quest is still open.\n")
	return b.String()
}

func writeQuestList(b *strings.Builder, status string) {
	found := false
	for _, q := range quests {
		if q.Status != status {
			continue
		}
		found = true
		id := strconv.FormatUint(q.ID, 10)
		b.WriteString("- [#" + id + " — " + q.Title + "](quest/" + id + ")")
		if len(q.Bounty) > 0 {
			b.WriteString(" · 💰 " + q.Bounty.String())
		}
		if status != StatusOpen {
			b.WriteString(" · by " + assigneeString(q))
		}
		b.WriteString("\n")
	}
	if !found {
		b.WriteString("_(none)_\n")
	}
}

func renderQuest(id uint64) string {
	for _, q := range quests {
		if q.ID != id {
			continue
		}
		var b strings.Builder
		b.WriteString("# Quest #" + strconv.FormatUint(q.ID, 10) + " — " + q.Title + "\n\n")
		b.WriteString("**Status:** " + q.Status + "\n\n")
		b.WriteString("**Posted by:** `" + q.Poster.String() + "`\n\n")
		b.WriteString("**Claimed by:** `" + assigneeString(q) + "`\n\n")
		if len(q.Bounty) > 0 {
			b.WriteString("**Bounty:** `" + q.Bounty.String() + "` — held in escrow by the board")
			switch q.Status {
			case StatusDone:
				b.WriteString(", paid to the adventurer on completion")
			case StatusCancelled:
				b.WriteString(", refunded to the poster on cancellation")
			}
			b.WriteString("\n\n")
		}
		if q.Desc != "" {
			b.WriteString("## The quest\n\n" + q.Desc + "\n\n")
		}
		b.WriteString("---\n\n[Back to the board]()\n")
		return b.String()
	}
	return "# Gnome Tavern — Quest Board\n\nQuest #" + strconv.FormatUint(id, 10) + " does not exist.\n\n[Back to the board]()\n"
}
