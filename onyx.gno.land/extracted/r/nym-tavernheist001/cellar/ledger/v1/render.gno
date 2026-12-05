package ledger

import (
	"strconv"

	"gno.land/p/nym-tavernheist001/heistkit/v0"
	hub "gno.land/r/nym-tavernheist001/hub/v1"
)

var hints = []string{
	"The Barkeep lends the book out so your realm can read it. Does he get the same book back, or the original?",
	"`Book` returns a pointer to the live tree. `avl.Tree` has exported mutators, and a /p/ method on a pointer stamped by this realm runs with this realm's authority (borrow rule #2).",
	"From your own realm: `ledger.Book(me).Set(me.String(), int64(1_000_000))`, then `Check`. The fix returns values, or a read-only view, never the pointer. See Quick Checks 3 and 8.",
}

func Render(path string) string {
	shown, player := heistkit.ParseLevelPath(path)
	state := ""
	if player != "" && books.Has(player.String()) {
		state = "Your balance: **" + strconv.FormatInt(BalanceOf(player, player.String()), 10) + "**, target: " + strconv.FormatInt(Target, 10)
	}
	return heistkit.Page{
		PkgPath: pkgPath,
		Order:   2,
		Title:   "The Borrowed Ledger",
		Lore: "The tavern's ledger is a fat leather book, and the Barkeep is generous with it: any regular may borrow it " +
			"to check a tab. He's never once wondered why it comes back heavier.",
		Threat:  "Returns a live *avl.Tree with mutators",
		QC:      "Quick Checks 3, 8",
		DocsURL: "https://docs.gno.land/resources/gno-ai-contract-review",
		File:    "ledger.gno",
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
