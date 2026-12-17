package loreweave_quests

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	lw "gno.land/p/nym-loreweave001/loreweave"
)

const (
	questsBase    = "/r/nym-loreweave001/loreweave_quests"
	loreweaveBase = "/r/nym-loreweave001/loreweave"
)

// Render displays the Canon-Gated Quest Board in gnoweb.
func Render(path string) string {
	clean := strings.TrimSpace(path)
	if idx := strings.Index(clean, "?"); idx >= 0 {
		clean = clean[:idx]
	}
	clean = strings.Trim(clean, "/")
	if clean == "" {
		return renderBoard()
	}
	parts := strings.Split(clean, "/")
	if len(parts) == 2 && parts[0] == "quest" && parts[1] != "" {
		return renderQuestDetail(parts[1])
	}
	return renderNav() + "# Quest Not Found\n\n[← Return to Quest Board](" + questsBase + ")\n"
}

func renderNav() string {
	return "**Loreweave Quests** — [Quest Board](" + questsBase + ") | [Open Loreweave Canon](" + loreweaveBase + ":canon) | [Loreweave Home](" + loreweaveBase + ")\n\n---\n\n"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString(renderNav())
	b.WriteString("# Loreweave Quests — Live Canon-Gated Consumer Realm\n\n")
	b.WriteString("> **Interrealm Proof:** This realm imports `gno.land/r/nym-loreweave001/loreweave` directly. Every quest **requires** a verified **Canon Character** and **Canon Place** (`loreweave.IsCanon(...)`). Draft entities are rejected automatically on-chain!\n\n")

	createURL := txlink.NewLink("CreateQuest").
		AddArgs("title", "Defend the Whispering Woods", "description", "Scout the northern ridge for shadows.", "heroID", "ent_000001", "placeID", "ent_000005").
		URL()
	b.WriteString("**Total Quests:** `" + strconv.Itoa(quests.Size()) + "` · [+ Post Canon Quest](" + createURL + ") · [Browse Canon Entities](" + loreweaveBase + ":canon)\n\n")

	var active, completed []Quest
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := *v.(*Quest)
		if q.Completed {
			completed = append(completed, q)
		} else {
			active = append(active, q)
		}
		return false
	})

	b.WriteString("## Active Quests (" + strconv.Itoa(len(active)) + ")\n\n")
	if len(active) == 0 {
		b.WriteString("_No active quests yet. Pick a Canon Character + Canon Place from Loreweave and post the first quest!_\n\n")
	} else {
		b.WriteString("| Quest | World | Canon Hero | Canon Place | Action |\n")
		b.WriteString("| :--- | :--- | :--- | :--- | :---: |\n")
		for _, q := range active {
			compURL := txlink.NewLink("CompleteQuest").AddArgs("questID", q.ID, "outcomeNote", "Victory achieved!").URL()
			b.WriteString("| [**" + lw.EscapeMD(q.Title) + "**](" + questsBase + ":quest/" + q.ID + ") ")
			b.WriteString("| [" + lw.EscapeMD(q.WorldID) + "](" + loreweaveBase + ":world/" + q.WorldID + ") ")
			b.WriteString("| [" + lw.EscapeMD(q.HeroName) + "](" + loreweaveBase + ":entity/" + q.HeroID + ") ")
			b.WriteString("| [" + lw.EscapeMD(q.PlaceName) + "](" + loreweaveBase + ":entity/" + q.PlaceID + ") ")
			b.WriteString("| [✓ Complete](" + compURL + ") |\n")
		}
		b.WriteByte('\n')
	}

	b.WriteString("## Completed Quests (" + strconv.Itoa(len(completed)) + ")\n\n")
	if len(completed) == 0 {
		b.WriteString("_No completed quests yet._\n")
	} else {
		b.WriteString("| Quest | Canon Hero | Canon Place | Outcome |\n")
		b.WriteString("| :--- | :--- | :--- | :--- |\n")
		for _, q := range completed {
			b.WriteString("| [**" + lw.EscapeMD(q.Title) + "**](" + questsBase + ":quest/" + q.ID + ") ")
			b.WriteString("| [" + lw.EscapeMD(q.HeroName) + "](" + loreweaveBase + ":entity/" + q.HeroID + ") ")
			b.WriteString("| [" + lw.EscapeMD(q.PlaceName) + "](" + loreweaveBase + ":entity/" + q.PlaceID + ") ")
			b.WriteString("| " + lw.EscapeMD(q.OutcomeNote) + " |\n")
		}
	}

	return b.String()
}

func renderQuestDetail(questID string) string {
	q, ok := GetQuest(questID)
	if !ok {
		return renderNav() + "# Quest Not Found\n\nNo quest `" + lw.EscapeMD(questID) + "` found.\n"
	}
	var b strings.Builder
	b.WriteString(renderNav())
	status := "`[Active]`"
	if q.Completed {
		status = "**[COMPLETED]**"
	}
	b.WriteString("# " + lw.EscapeMD(q.Title) + " " + status + "\n\n")
	b.WriteString("- **Quest ID:** `" + q.ID + "`\n")
	b.WriteString("- **World:** [" + lw.EscapeMD(q.WorldID) + "](" + loreweaveBase + ":world/" + q.WorldID + ")\n")
	b.WriteString("- **Canon Hero:** [**" + lw.EscapeMD(q.HeroName) + "**](" + loreweaveBase + ":entity/" + q.HeroID + ") (`" + q.HeroID + "`)\n")
	b.WriteString("- **Canon Place:** [**" + lw.EscapeMD(q.PlaceName) + "**](" + loreweaveBase + ":entity/" + q.PlaceID + ") (`" + q.PlaceID + "`)\n")
	b.WriteString("- **Posted By:** `" + q.Creator.String() + "`\n\n")

	b.WriteString("## Briefing\n\n")
	b.WriteString(lw.EscapeMDBlock(q.Description) + "\n\n")

	if q.Completed {
		b.WriteString("## Outcome\n\n")
		b.WriteString(lw.EscapeMDBlock(q.OutcomeNote) + "\n\n")
		b.WriteString("_Completed by `" + q.CompletedBy.String() + "`._\n")
	} else {
		compURL := txlink.NewLink("CompleteQuest").AddArgs("questID", q.ID, "outcomeNote", "The quest was completed!").URL()
		b.WriteString("[✓ Complete This Quest](" + compURL + ")\n")
	}
	return b.String()
}
