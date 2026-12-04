package tavernmarket

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// realmPath is this realm's own package path, used in the copy-paste
// commands on listing pages. It must match the module path in
// gnomod.toml; on the Onyx deployment it becomes
// gno.land/r/<deployer-address>/tavernmarket.
const realmPath = "gno.land/r/g1lvrcst5vlfep7v4uhgv508swuzgaplwh0nq99y/tavernmarket"

// Render is the shopfront. The path argument and every stored title /
// description are attacker-controlled input (anyone can list any
// text), so user strings go through sanitize.InlineText and the output
// is plain markdown built with strings.Builder — no raw-HTML
// passthrough. Listings are walked by sequential ID (newest first)
// rather than by AVL key order: AVL keys are strings, so key order
// would scramble IDs >= 10 ("10" < "2" lexicographically).
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "sold":
		return renderSold()
	case strings.HasPrefix(path, "listing/"):
		return renderListing(strings.TrimPrefix(path, "listing/"))
	default:
		return "404 — try the market home, `sold`, or `listing/<id>`."
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Marketplace\n\n")
	b.WriteString("Fixed-price stalls inside the Gnome Tavern. Prices in GNOT (paid in ugnot).\n\n")
	b.WriteString("**Sell:** `gnokey maketx call -pkgpath " + realmPath + " -func List -args \"<title>\" -args \"<description>\" -args <price-ugnot>`\n\n")
	b.WriteString("**Buy:** open a listing page below for its exact buy command.\n\n")
	b.WriteString("## Open stalls\n\n")
	found := false
	for id := nextID - 1; id >= 0; id-- {
		l := getListing(id)
		if l == nil || l.Status != StatusOpen {
			continue
		}
		found = true
		b.WriteString("- [#" + strconv.Itoa(int(l.ID)) + " " +
			sanitize.InlineText(l.Title) + "](/r/" + strings.TrimPrefix(realmPath, "gno.land/r/") +
			":listing/" + strconv.Itoa(int(l.ID)) + ") · " +
			formatGNOT(l.PriceUgnot) + " · seller " + l.Seller.String() + "\n")
	}
	if !found {
		b.WriteString("No open stalls yet — be the first to list something.\n")
	}
	b.WriteString("\n[Board of completed trades](/r/" + strings.TrimPrefix(realmPath, "gno.land/r/") + ":sold)\n")
	return b.String()
}

func renderSold() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Marketplace — Sold Board\n\n")
	b.WriteString("Every completed trade, newest first. This board is the realm's public record that real trades happened.\n\n")
	found := false
	for id := nextID - 1; id >= 0; id-- {
		l := getListing(id)
		if l == nil || l.Status != StatusSold {
			continue
		}
		found = true
		b.WriteString("- #" + strconv.Itoa(int(l.ID)) + " " +
			sanitize.InlineText(l.Title) + " · " + formatGNOT(l.PriceUgnot) +
			" · " + l.Seller.String() + " → " + l.Buyer.String() + "\n")
	}
	if !found {
		b.WriteString("No trades yet.\n")
	}
	return b.String()
}

func renderListing(idStr string) string {
	id, err := strconv.ParseInt(idStr, 10, 64)
	if err != nil {
		return "404 — bad listing id."
	}
	l := getListing(id)
	if l == nil {
		return "404 — no such listing."
	}
	var b strings.Builder
	b.WriteString("# #" + strconv.Itoa(int(l.ID)) + " " + sanitize.InlineText(l.Title) + "\n\n")
	b.WriteString(sanitize.InlineText(l.Description) + "\n\n")
	b.WriteString("- Price: **" + formatGNOT(l.PriceUgnot) + "** (" + strconv.Itoa(int(l.PriceUgnot)) + " ugnot)\n")
	b.WriteString("- Seller: " + l.Seller.String() + "\n")
	b.WriteString("- Status: " + statusString(l.Status) + "\n")
	if l.Status == StatusSold {
		b.WriteString("- Buyer: " + l.Buyer.String() + "\n")
	}
	if l.Status == StatusOpen {
		b.WriteString("\nBuy it (attach exactly the price; any excess is refunded in the same transaction):\n\n")
		b.WriteString("```\ngnokey maketx call -pkgpath " + realmPath + " -func Buy -args " +
			strconv.Itoa(int(l.ID)) + " -send " + strconv.Itoa(int(l.PriceUgnot)) + "ugnot " +
			"-gas-fee 1000000ugnot -gas-wanted 10000000 <your-key>\n```\n")
	}
	return b.String()
}

func statusString(s ListingStatus) string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusSold:
		return "sold"
	case StatusCancelled:
		return "cancelled"
	}
	return "unknown"
}

// formatGNOT renders an integer ugnot amount as GNOT using integer
// math only — no floats anywhere near money (design §5, item 9).
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	rem := ugnot % 1000000
	if rem == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	frac := strconv.FormatInt(rem, 10)
	for len(frac) < 6 {
		frac = "0" + frac
	}
	frac = strings.TrimRight(frac, "0")
	return strconv.FormatInt(whole, 10) + "." + frac + " GNOT"
}
