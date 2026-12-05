package bard

import (
	"strconv"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v0"
)

var hints = []string{
	"The bard will play any song you hand him. Look closely at what he hands your song in return.",
	"`hat` is a live realm token minted with `cur.Sub` for your purse, and it is current for as long as `Encore` runs. Whoever holds a current realm token can build a banker with it.",
	"Your song: `banker.NewBanker(banker.BankerTypeRealmSend, hat).SendCoins(hat.Address(), you, all)`. The fix never gives caller code `cur` or a Sub token; pass an address, or don't call caller code at all. See Quick Check 4 and Class 1a.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && stages.Has(player.String()) {
		state = "Purse " + heistkit.Code(PurseAddress(player).String()) + " holds **" + heistkit.Ugnot(PurseBalance(player)) +
			"**, encores played: " + strconv.Itoa(Encores(player))
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   4,
		Title:   "The Bard's Callback",
		Lore: "Fennimore the bard takes requests. Hand him a song and he'll sing it, and when the last verse lands " +
			"he passes his own purse round as the hat, trusting the room to drop coins in. The room has always been honest. " +
			"The room has never been you.",
		Threat:  "Invokes a caller callback with a live realm token",
		QC:      "Quick Check 4",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "bard.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
