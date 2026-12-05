package doorman

import (
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v0"
)

var hints = []string{
	"Who does the doorman think is handing over the keys? Read `HandOverKeys` and ask where he gets that name.",
	"An `address` argument is just a string the caller typed. Anyone can type Brannigan's address.",
	"Call `HandOverKeys(Brannigan(), <your address>)`, then `Check`. The fix derives the caller from `cur.Previous()`. See Quick Check 1.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && doors.Has(player.String()) {
		k := Keyholder(player)
		state = "Keyholder: " + heistkit.Code(k.String())
		if k == player {
			state += " (that's you)"
		} else if k == brannigan {
			state += " (Brannigan)"
		}
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   0,
		Title:   "The Doorman",
		Lore: "Brannigan's had the cellar keys since before the ale went sour. The new doorman is keen, " +
			"polite and very literal: tell him whose keys they are and he'll pass them along, no questions asked. " +
			"Brannigan has never once been asked to prove he's Brannigan.",
		Threat:  "Trusts a caller-supplied address for identity",
		QC:      "Quick Check 1",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "doorman.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Hand over keys", heistkit.TxLink(pkgPath, "HandOverKeys")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
