package btcgnomes

import (
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay"
)

const webApp = "https://vubui6667.github.io/realm-tap/"

// The web app keeps the gnomes sold for real bitcoin apart from the ones sold for test coins: both
// collections count from 1.
func bitcoinPath() string {
	if realBitcoin(payTo) {
		return "bitcoin/"
	}
	return ""
}

func payPage() string { return webApp + "#/" + bitcoinPath() + "pay/" }
func appPage() string { return webApp + "#/" + bitcoinPath() + "gnomes" }

// renders is where the 3D renders of each gnome are, made from its traits by the web app's own
// three.js scene and published with the app (web/scripts/gnome-snapshots.mjs): <id>.png and <id>-s.png.
func renders() string { return webApp + "gnomes/" + bitcoinPath() }

func Render(path string) string {
	if path != "" {
		return renderGnome(path)
	}
	var b strings.Builder
	b.WriteString("# Sats Gnomes\n\n")
	b.WriteString("Gnomes on Gno.land, paid for in bitcoin from any wallet. Each one is a GRC-721 token, and its " +
		"look is drawn from the Bitcoin transaction that paid for it. This realm is an example " +
		"[btcpay](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay") + ") integration: it never parses a Bitcoin transaction.\n\n")
	b.WriteString("**" + strconv.FormatUint(minted, 10) + "** of " + strconv.Itoa(MaxSupply) + " minted · **" +
		commas(price) + " sats** each · " + strconv.Itoa(waiting.Size()) + " waiting for payment\n\n")
	b.WriteString("> [!NOTE] How\n> 1. Mint below. It returns a btcpay invoice.\n" +
		"> 2. Open the invoice's **pay** link and send the exact amount within about 12 Bitcoin blocks.\n" +
		"> 3. Once it confirms, the relay bot mints your gnome (or call `Claim` with the invoice id).\n\n")
	if realBitcoin(payTo) {
		b.WriteString("> [!WARNING] Real bitcoin\n> Payments can't be undone. A wrong amount, or one mined too late, still " +
			"reaches the collection's address but mints nothing.\n\n")
	}
	b.WriteString("<gno-form exec=\"Mint\">\n</gno-form>\n\n")

	if waiting.Size() > 0 {
		b.WriteString("## Waiting for payment\n\n| Invoice | Buyer | |\n|---|---|---|\n")
		waiting.Iterate("", "", func(k string, _ any) bool {
			o := orders.Get(k).(*Order)
			inv := strconv.FormatUint(o.Invoice, 10)
			b.WriteString("| [#" + inv + "](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay") + ":" + inv + ") | `" + short(o.Buyer.String()) +
				"` | [pay](" + payPage() + inv + ") |\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## The gnomes\n\n")
	if gnomes.Size() == 0 {
		b.WriteString("_None minted yet._\n")
		return b.String()
	}
	shown := 0
	gnomes.ReverseIterate("", "", func(tid string, _ any) bool {
		owner, _ := teller.OwnerOf(grc721.TokenID(tid))
		b.WriteString("[![Sats Gnome #" + tid + " in 3D](" + renders() + tid + "-s.png)](:" + tid + ")\n" +
			"**#" + tid + "** · `" + short(owner.String()) + "`\n\n")
		shown++
		return shown >= 24
	})
	return b.String()
}

func renderGnome(tid string) string {
	v := gnomes.Get(tid)
	if v == nil {
		return "# No such gnome\n"
	}
	o := v.(*Order)
	owner, _ := teller.OwnerOf(grc721.TokenID(tid))
	inv := strconv.FormatUint(o.Invoice, 10)
	tx := "[" + o.PaidTx[:8] + "…" + o.PaidTx[len(o.PaidTx)-6:] + "](" + explorer() + "/tx/" + o.PaidTx + ")"
	paid := "Bitcoin transaction " + tx
	if btcpay.IsPaid(o.Invoice) {
		in := btcpay.Get(o.Invoice)
		paid = commas(in.Sats) + " sats in Bitcoin block " + commas(in.PaidHeight) + ", transaction " + tx
	}
	var b strings.Builder
	b.WriteString("# Sats Gnome #" + tid + "\n\n![Sats Gnome #" + tid + " in 3D](" + renders() + tid + ".png)\n\n")
	b.WriteString("_Rendered in 3D from the traits below by the [Realm Tap web app](" + appPage() + "), where you can turn it._\n\n")
	b.WriteString("- **Owner:** `" + owner.String() + "`\n")
	b.WriteString("- **Paid with:** " + paid + "\n")
	b.WriteString("- **Invoice:** [btcpay #" + inv + "](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcpay") + ":" + inv + ")\n")
	b.WriteString("- **Token:** " + Symbol() + " #" + tid + ", GRC-721 in this realm\n\n")
	b.WriteString("Its sky, hat, coat, beard, eyes and what it carries are read from sha256 of the paying transaction and the " +
		"token id, so the same payment always draws the same gnome. This realm draws the same traits itself, as an SVG " +
		"stored nowhere but computed on chain:\n\n![Gnome #" + tid + " drawn on chain](" + imageURI(tid, o.PaidTx) + ")\n\n")
	if isCarried(o.Invoice) {
		b.WriteString("> [!NOTE] Carried over\n> This gnome was first minted by the collection's first version and minted " +
			"here again for the same payment. That is why the invoice names the first version as its merchant. Earlier " +
			"versions are retired; this realm is the collection.\n\n")
	}
	b.WriteString("[All gnomes](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcgnomes") + ")\n")
	return b.String()
}

func isCarried(invoice uint64) bool {
	for _, c := range carried {
		if c.Invoice == invoice {
			return true
		}
	}
	return false
}

// explorer follows the network of the collection's address.
func explorer() string {
	if realBitcoin(payTo) {
		return "https://mempool.space"
	}
	return "https://mempool.space/testnet4"
}

// commas formats 1234567 as 1,234,567.
func commas(v uint64) string {
	s := strconv.FormatUint(v, 10)
	for i := len(s) - 3; i > 0; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	return s
}

func link(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

func short(a string) string { return a[:6] + "…" + a[len(a)-4:] }
