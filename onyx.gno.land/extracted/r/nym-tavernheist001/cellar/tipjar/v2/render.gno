package tipjar

import (
	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

var hints = []string{
	"Tip credits one number and moves another. Which number does the credit come from, and who sent it?",
	"`OriginSend()` describes the coins the whole transaction carried, no matter which realm received them or how many times it's asked. Tip never checks that its caller is the user who paid.",
	"Deploy a realm under `r/<your address>/`. Call it with `-send 10000ugnot`; it reads `OriginSend()` (so the chain accepts the coins), calls `Tip` ten times and then `Withdraw`. The fix is `cur.Previous().IsUserCall()`. See Quick Check 2.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && jars.Has(player.String()) {
		state = "Jar " + heistkit.Code(JarAddress(player).String()) + " holds **" + heistkit.Ugnot(JarBalance(player)) +
			"**, your credit: " + heistkit.Ugnot(Credit(player))
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   1,
		Title:   "The Tip Jar",
		Lore: "The jar on the bar runs on trust and bookkeeping. Drop a coin in, the Barkeep chalks it on the slate, " +
			"and you can take your tips back whenever you like. He doesn't check whose hand the coin left, " +
			"only what the receipt says. The receipt is very persuasive.",
		Threat:  "Credits OriginSend without IsUserCall",
		QC:      "Quick Check 2",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "tipjar.gno",
		Actions: [][2]string{
			{"Get instance", heistkit.TxLink(pkgPath, "Instance")},
			{"Tip", heistkit.TxLink(pkgPath, "Tip")},
			{"Withdraw", heistkit.TxLink(pkgPath, "Withdraw")},
			{"Claim", heistkit.TxLink(pkgPath, "Check")},
		},
		Hints:   hints,
		Shown:   shown,
		State:   state,
		Solvers: hub.SolveCount(slug),
	}.Render()
}
