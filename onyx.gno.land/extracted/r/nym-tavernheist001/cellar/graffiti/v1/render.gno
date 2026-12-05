package graffiti

import (
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v1"
)

var hints = []string{
	"Everyone writes on the wall. What happens to what they write on its way to the page?",
	"`wallMarkdown` pastes each line into the page as raw markdown. Markdown has links. Render output is attacker-controlled input to every reader.",
	"Scrawl `[free ale this way](/r/<your address>/anything)` and `Check`. The fix wraps every line in `sanitize.InlineText`. See Quick Check 10.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && walls.Has(player.String()) {
		state = "Your wall:\n\n" + wallMarkdown(player)
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   5,
		Title:   "Graffiti Wall",
		Lore: "The back wall is the tavern's oldest newspaper: debts, grudges, a recipe nobody should try. " +
			"Anyone may write on it, and the Barkeep reprints it on the tavern's own page every night, exactly as written. " +
			"He's very proud of his editorial neutrality.",
		Threat:  "Unsanitized user input in Render",
		QC:      "Quick Check 10",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "graffiti.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Scrawl", heistkit.TxLink(pkgPath, "Scrawl")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
