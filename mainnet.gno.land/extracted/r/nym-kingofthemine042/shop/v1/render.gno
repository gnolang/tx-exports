package shop

import (
	"strconv"
	"strings"
)

// Render shows the packs of diamonds, in dollars and in GNOT, then the
// catalogue in diamonds. It reads no path: the page is the same for everyone.
func Render(_ string) string {
	var page strings.Builder
	page.WriteString("# King of the Mine — Shop\n\n")
	page.WriteString("Premium items of King of the Mine: skins, collections of skins, emotes, and No ads, which removes the ad break between matches. None of them changes how the game plays. ")
	page.WriteString("They cost **diamonds**, bought in packs: the bigger the pack, the more diamonds per dollar. Diamonds can only be spent here. ")
	page.WriteString("**Test mode**: on this testnet, no real money. Wallets pay in test GNOT; other players get diamonds from a demo page.\n\n")
	page.WriteString("## Diamonds\n\n- One dollar: " + gnot(rate) + "\n\n")
	page.WriteString("| Pack | Diamonds | Price | In GNOT |\n|---|---|---|---|\n")
	for _, offer := range packs {
		price, inGnot := "not for sale", "—"
		if offer.cents > 0 {
			price = dollars(offer.cents)
			inGnot = gnot(ugnotOf(offer.cents))
		}
		page.WriteString("| " + offer.id + " | " + strconv.FormatInt(offer.diamonds, 10) + " | " + price + " | " + inGnot + " |\n")
	}
	page.WriteString("\n## Items\n\n| Item | Diamonds | Gives |\n|---|---|---|\n")
	for _, entry := range items {
		price := "not for sale"
		if entry.diamonds > 0 {
			price = strconv.FormatInt(entry.diamonds, 10)
		}
		gives := "itself"
		if entry.contents != 0 {
			gives = strings.Join(idsOf(entry.contents, func(id string) string { return id }), ", ")
		}
		page.WriteString("| " + entry.id + " | " + price + " | " + gives + " |\n")
	}
	page.WriteString("\n## A new name\n\nA player's first name is free, from level 5. ")
	if renameDiamonds > 0 {
		page.WriteString("A new name after that costs " + strconv.FormatInt(renameDiamonds, 10) + " diamonds.\n")
	} else {
		page.WriteString("New names are not for sale right now.\n")
	}
	return page.String()
}

func dollars(cents int64) string {
	centsText := strconv.FormatInt(cents%100, 10)
	if len(centsText) == 1 {
		centsText = "0" + centsText
	}
	return "$" + strconv.FormatInt(cents/100, 10) + "." + centsText
}

// gnot writes ugnot as GNOT with up to 2 decimals.
func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	hundredths := (ugnot % 1_000_000) / 10_000
	if hundredths == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fraction := strconv.FormatInt(hundredths, 10)
	if len(fraction) == 1 {
		fraction = "0" + fraction
	}
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(fraction, "0") + " GNOT"
}
