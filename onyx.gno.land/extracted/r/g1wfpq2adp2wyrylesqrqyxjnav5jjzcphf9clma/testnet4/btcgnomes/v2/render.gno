package btcgnomes

import (
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"
)

const payPage = "https://vubui6667.github.io/realm-tap/#/pay/"

func Render(path string) string {
	if path != "" {
		return renderGnome(path)
	}
	var b strings.Builder
	b.WriteString("# Sats Gnomes\n\n")
	b.WriteString("Gnomes on Gno.land, paid for in bitcoin from any wallet. Each one is a GRC-721 token, and its " +
		"look is drawn from the Bitcoin transaction that paid for it. This realm is an example " +
		"[btcpay](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v4") + ") integration: it never parses a Bitcoin transaction.\n\n")
	b.WriteString("**" + strconv.FormatUint(minted, 10) + "** of " + strconv.Itoa(MaxSupply) + " minted · **" +
		strconv.FormatUint(price, 10) + " sats** each · " + strconv.Itoa(waiting.Size()) + " waiting for payment\n\n")
	b.WriteString("> [!NOTE] How\n> 1. Mint below. It returns a btcpay invoice.\n" +
		"> 2. Open the invoice's **pay** link and send the exact amount within about 12 Bitcoin blocks.\n" +
		"> 3. Once it confirms, the relay bot mints your gnome (or call `Claim` with the invoice id).\n\n")
	b.WriteString("<gno-form exec=\"Mint\">\n</gno-form>\n\n")

	if waiting.Size() > 0 {
		b.WriteString("## Waiting for payment\n\n| Invoice | Buyer | |\n|---|---|---|\n")
		waiting.Iterate("", "", func(k string, _ any) bool {
			o := orders.Get(k).(*Order)
			inv := strconv.FormatUint(o.Invoice, 10)
			b.WriteString("| [#" + inv + "](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v4") + ":" + inv + ") | `" + short(o.Buyer.String()) +
				"` | [pay](" + payPage + inv + ") |\n")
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
	gnomes.ReverseIterate("", "", func(tid string, v any) bool {
		o := v.(*Order)
		owner, _ := teller.OwnerOf(grc721.TokenID(tid))
		b.WriteString("[![Gnome #" + tid + "](" + imageURI(tid, o.PaidTx) + ")](:" + tid + ")\n" +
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
	return "# Sats Gnome #" + tid + "\n\n![Gnome #" + tid + "](" + imageURI(tid, o.PaidTx) + ")\n\n" +
		"| | |\n|---|---|\n" +
		"| Owner | `" + owner.String() + "` |\n" +
		"| Paid by | Bitcoin transaction `" + o.PaidTx + "` |\n" +
		"| Invoice | [#" + inv + "](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v4") + ":" + inv + ") |\n" +
		"| Token | `" + token.ID() + "` / " + tid + " |\n\n" +
		"[All gnomes](" + link("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcgnomes/v2") + ")\n"
}

func link(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

func short(a string) string { return a[:6] + "…" + a[len(a)-4:] }
