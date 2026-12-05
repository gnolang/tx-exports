package dice

import (
	"strconv"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

var hints = []string{
	"The dice-master swears the dice are fair. Read `Face`: what goes into a roll, and could you know it in advance?",
	"Block height and block time are identical for every call in one transaction, and the nonce is public. Anything a realm can read, a realm can compute.",
	"In your realm, loop five times: `g := dice.Face(me, dice.Nonce(me))`, then `dice.Roll(cross(cur), g)`. Fixes: no randomness from chain state a caller can see; at least, take rolls only by direct user call, one per block. Not a review-guide quick check: classic on-chain randomness.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && tables.Has(player.String()) {
		state = "Rolls thrown: " + strconv.Itoa(Nonce(player)) + ", best streak: **" + strconv.Itoa(Best(player)) + "** of " + strconv.Itoa(Streak)
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   6,
		Title:   "Loaded Dice",
		Lore: "Old Pell runs the dice table in the corner and swears on his mother's tankard the bones are fair. " +
			"They are, in a sense: they're perfectly honest about the time and the block number. " +
			"Call five in a row and the table is yours.",
		Threat:  "Randomness from block height and time",
		QC:      "On-chain randomness",
		DocsURL: "https://docs.gno.land/resources/gno-security-guide",
		File:    "dice.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Roll", heistkit.TxLink(pkgPath, "Roll")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
