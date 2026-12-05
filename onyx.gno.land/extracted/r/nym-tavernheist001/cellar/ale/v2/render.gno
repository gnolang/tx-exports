package ale

import (
	"strconv"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

var hints = []string{
	"Pour checks that you have enough before it pours. Does it? Read the condition slowly.",
	"`bal` and `amount` are `uint64`. An unsigned number is never below zero, so `bal-amount >= 0` is always true, and 10 - 11 wraps to 18446744073709551615.",
	"`Pour(House(), 11)`, then `Check`. The fix compares before subtracting: `if amount > bal { panic(...) }`. Gno integers wrap like Go's.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && taprooms.Has(player.String()) {
		state = "Your tankard: **" + strconv.FormatUint(Pints(player, player), 10) + "** pints, the house: " +
			strconv.FormatUint(Pints(player, house), 10) + ", total ever brewed: " + strconv.FormatUint(Supply, 10)
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   7,
		Title:   "Spilled Ale",
		Lore: "A hundred pints in the taproom and the Barkeep knows where every one of them is, because he checks " +
			"before every pour that you aren't giving away more than you've got. He checks very carefully. " +
			"He has also never once found a problem.",
		Threat:  "Unsigned underflow wraps around",
		QC:      "Integer semantics",
		DocsURL: "https://docs.gno.land/resources/effective-gno",
		File:    "ale.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Pour", heistkit.TxLink(pkgPath, "Pour")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
