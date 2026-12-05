package impostor

import (
	"strconv"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v2"
)

var hints = []string{
	"The vault keeper asks every coin what it is. Does he ever check it's telling the truth?",
	"`Coin` is an interface: any realm can declare a type with `Denom()` and `Amount()`. The duplicate-spend check only runs when the coin really is a `*Doubloon`.",
	"In your realm declare `type Fake struct{}` whose `Denom()` returns \"doubloon\" and `Amount()` returns 1000000, then `Deposit(cross(cur), Fake{})`. The fix asserts `c.(*Doubloon)` before trusting anything. See Quick Check 5.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && vaults.Has(player.String()) {
		state = "Vault credit: **" + strconv.FormatInt(Credit(player), 10) + "**, doubloons struck: " +
			strconv.FormatInt(Struck(player), 10) + " of " + strconv.FormatInt(MintCap, 10) + ", target: " + strconv.FormatInt(Target, 10)
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   3,
		Title:   "The Impostor",
		Lore: "The vault keeper is half blind and wholly proud. He won't bite a coin; that would be vulgar. " +
			"He simply asks it, politely, what it is, and writes down the answer. Doubloons have never lied to him. " +
			"He has never met anything that wasn't a doubloon.",
		Threat:  "Interface parameter without a canonical type assert",
		QC:      "Quick Check 5",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "impostor.gno",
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
