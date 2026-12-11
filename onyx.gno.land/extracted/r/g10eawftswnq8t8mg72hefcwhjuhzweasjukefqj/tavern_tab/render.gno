// Render draws the tavern board for gnoweb. No separate frontend:
// the board IS the frontend, rendered by the realm itself.
package tavern_tab

import (
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render returns a page for gnoweb. "" is home, "/tabs" lists open tabs.
func Render(path string) string {
	if path == "/tabs" {
		return renderTabs()
	}
	return renderHome()
}

func renderHome() string {
	out := "# 🍻 Rounds & Regulars — The Tavern Tab\n\n"
	out += "Open a tab, order drinks, buy a round for the whole table, fill the Cheer meter, trigger Happy Hour, become a Regular.\n\n"

	// Cheer / Happy Hour banner.
	if isHappyHour() {
		out += ufmt.Sprintf("## 🎉 HAPPY HOUR — all drinks HALF PRICE until block %d!\n\n", happyUntil)
	} else {
		out += ufmt.Sprintf("## Cheer: %d/%d — buy rounds to trigger Happy Hour\n\n", cheer, cheerTarget)
	}

	// Menu.
	out += "## Menu\n\n"
	out += "| Drink | Price |\n|---|---|\n"
	out += ufmt.Sprintf("| Ale | %d ugnot (0.1 GNOT) |\n", priceAle)
	out += ufmt.Sprintf("| Mead | %d ugnot (0.25 GNOT) |\n", priceMead)
	out += ufmt.Sprintf("| Stout | %d ugnot (0.4 GNOT) |\n", priceStout)
	out += ufmt.Sprintf("| Reserve | %d ugnot (1.0 GNOT) |\n", priceReserve)
	out += "\nRegulars (3+ rounds bought) get 10% off every order. Happy Hour halves every price.\n\n"

	// Top regulars.
	out += "## Top Regulars (rounds bought)\n\n"
	top := topN(5, func(t *Tab) int { return t.Rounds })
	if len(top) == 0 {
		out += "No rounds bought yet — be the first to buy one!\n\n"
	} else {
		for i, line := range top {
			out += ufmt.Sprintf("%d. %s\n", i+1, line)
		}
		out += "\n"
	}

	// Top drinkers.
	out += "## Biggest Tabs (drinks enjoyed)\n\n"
	drinkers := topN(5, func(t *Tab) int { return t.Drinks })
	if len(drinkers) == 0 {
		out += "No drinks served yet.\n\n"
	} else {
		for i, line := range drinkers {
			out += ufmt.Sprintf("%d. %s\n", i+1, line)
		}
		out += "\n"
	}

	// Recent toasts.
	out += "## Recent toasts\n\n"
	if len(toasts) == 0 {
		out += "No toasts yet — buy a round and say something.\n\n"
	} else {
		for _, t := range toasts {
			// Toasts are user-supplied free text: sanitize before
			// writing them into the markdown board.
			out += "- \"" + sanitize.InlineText(t.Text) + "\" (by " + t.By.String() + ")\n"
		}
		out += "\n"
	}

	// Stats.
	out += "## Tavern stats\n\n"
	out += ufmt.Sprintf("- Open tabs: %d\n- Drinks served: %d\n- Rounds bought: %d\n- Tips to the barkeep: %d ugnot\n- Realm earnings: %d ugnot\n\n",
		tabs.Size(), drinksServed, roundsBought, tipsTotal, earnings)

	out += "## How to play (gnokey, Onyx testnet)\n\n"
	out += "```\n"
	out += "REMOTE=https://rpc.latest.testnets.gno.land:443\n"
	out += "REALM=gno.land/r/g10eawftswnq8t8mg72hefcwhjuhzweasjukefqj/tavern_tab\n"
	out += "gnokey maketx call -pkgpath $REALM -func OpenTab -gas-fee 10000ugnot -gas-wanted 8000000 -chainid onyx-1 -remote $REMOTE <yourkey>\n"
	out += "gnokey maketx call -pkgpath $REALM -func TopUp -send 1000000ugnot -gas-fee 10000ugnot -gas-wanted 8000000 -chainid onyx-1 -remote $REMOTE <yourkey>\n"
	out += "gnokey maketx call -pkgpath $REALM -func Order -args 1 -gas-fee 10000ugnot -gas-wanted 8000000 -chainid onyx-1 -remote $REMOTE <yourkey>\n"
	out += "gnokey maketx call -pkgpath $REALM -func BuyRound -args 2 -args \"For the tavern!\" -gas-fee 10000ugnot -gas-wanted 8000000 -chainid onyx-1 -remote $REMOTE <yourkey>\n"
	out += "gnokey maketx call -pkgpath $REALM -func SettleTab -gas-fee 10000ugnot -gas-wanted 8000000 -chainid onyx-1 -remote $REMOTE <yourkey>\n"
	out += "```\n"
	out += "\nDrinks: 1 Ale, 2 Mead, 3 Stout, 4 Reserve. See [/tabs](/tabs) for every open tab.\n"
	return out
}

func renderTabs() string {
	out := "# 🍻 Open tabs\n\n"
	if len(players) == 0 {
		out += "No open tabs — the tavern is empty. Open one and order something!\n"
		return out
	}
	out += "| Gnome | Balance (ugnot) | Drinks | Rounds | Regular |\n|---|---|---|---|---|\n"
	for _, p := range players {
		tab := mustTab(p)
		reg := "no"
		if tab.Regular {
			reg = "yes"
		}
		out += ufmt.Sprintf("| %s | %d | %d | %d | %s |\n",
			p.String(), tab.Balance, tab.Drinks, tab.Rounds, reg)
	}
	out += "\nBack to the [board](/) to see the Cheer meter and the menu.\n"
	return out
}
