package btcwall

import (
	"strings"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay"
)

// webApp is this wall in the web app: the wall that takes real bitcoin has a page of its own.
func webApp() string {
	if realBitcoin() {
		return "https://vubui6667.github.io/realm-tap/#/bitcoin/wall"
	}
	return "https://vubui6667.github.io/realm-tap/#/wall"
}

// Render shows how to post, the posts waiting for payment, and the paid wall.
func Render(_ string) string {
	tip, _ := btcrelay.Tip()
	network := btcrelay.Network()
	var b strings.Builder
	b.WriteString("# Bitcoin wall\n\n")
	b.WriteString("Pay a few sats from any Bitcoin wallet and your message goes up on Gno.land. ")
	b.WriteString("This realm checks the payment itself, against Bitcoin headers verified on Gno by the [relay realm](" +
		relayLink() + "): no bridge, no wrapped bitcoin, no oracle.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("### " + commas(paidCount) + "\npaid messages\n<gno-columns-sep />\n")
	b.WriteString("### " + commas(tip) + "\nBitcoin " + short(network) + " block seen by the relay\n<gno-columns-sep />\n")
	b.WriteString("### " + commas(Confirmations) + "\nconfirmation needed, counted by work\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("## Write on the wall\n\n")
	if payScript == "" {
		b.WriteString("> [!WARNING] Closed\n> This deployment has no valid Bitcoin address for " + network + ".\n\n")
	} else {
		b.WriteString("> [!NOTE] Three steps\n")
		most := ""
		if realBitcoin() {
			most = ", at most " + commas(MaxPostSats)
		}
		b.WriteString("> 1. Post your message below with an amount of sats: at least " + commas(MinSats) + most +
			", and not one already waiting for payment.\n")
		b.WriteString("> 2. Pay exactly that amount to `" + payTo + "` from any Bitcoin wallet, within " +
			commas(PayWindow) + " blocks (about 2 hours).\n")
		b.WriteString("> 3. Once the payment has " + commas(Confirmations) + " confirmation, the relay bot publishes it. " +
			"Anyone else may too, by calling `Confirm` with the payment's proof.\n\n")
		if realBitcoin() {
			b.WriteString("> [!WARNING] Real bitcoin\n> Payments can't be undone. A wrong amount, or one mined too late, " +
				"still reaches the wall's address but publishes nothing.\n\n")
		}
		b.WriteString("<gno-form exec=\"Post\">\n")
		b.WriteString("<gno-textarea name=\"message\" rows=\"3\" placeholder=\"Your message, up to 280 characters\" />\n")
		b.WriteString("<gno-input name=\"sats\" type=\"number\" placeholder=\"Amount in sats, for example 1337\" />\n")
		b.WriteString("</gno-form>\n\n")
		b.WriteString("<gno-button href=\"" + webApp() + "\" label=\"Or use the web app: QR code and live payment status\" variant=\"outline\" />\n\n")
	}

	b.WriteString("## Waiting for payment\n\n")
	waiting := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Note)
		if statusOf(p) != "pending" {
			return false
		}
		if waiting == 0 {
			b.WriteString("| Post | Pay exactly | Blocks left (about) | By |\n|---|---|---|---|\n")
		}
		b.WriteString("| #" + u64(p.ID) + " | **" + commas(p.Sats) + " sats** | " + commas(BlocksLeft(p.ID)) + " | `" +
			shortAddr(p.Author.String()) + "` |\n")
		waiting++
		return waiting >= 20
	})
	if waiting == 0 {
		b.WriteString("_Nothing is waiting right now._\n")
	}

	b.WriteString("\n## Paid messages\n\n")
	shown := 0
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Note)
		if p.PaidTx == "" {
			return false
		}
		b.WriteString("> " + escape(p.Message) + "\n>\n> " + commas(p.Sats) + " sats · block " + commas(p.Height) +
			" · [" + p.PaidTx[:8] + "…" + p.PaidTx[len(p.PaidTx)-6:] + "](" + explorer(network) + "/tx/" + p.PaidTx + ")" +
			" · by `" + shortAddr(p.Author.String()) + "` · #" + u64(p.ID) + "\n\n")
		shown++
		return shown >= 50
	})
	if shown == 0 {
		b.WriteString("_No paid messages yet. Be the first._\n")
	}
	return b.String()
}

// relayLink is the gnoweb path of the relay this wall trusts.
func relayLink() string {
	return strings.TrimPrefix("gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/bitcoin/btcrelay", "gno.land")
}

func explorer(network string) string {
	if network == "bitcoin-testnet4" {
		return "https://mempool.space/testnet4"
	}
	return "https://mempool.space"
}

func short(network string) string { return strings.TrimPrefix(network, "bitcoin-") }

func shortAddr(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

// commas formats 1234567 as 1,234,567.
func commas(v uint64) string {
	s := u64(v)
	var b strings.Builder
	for i, c := range s {
		if i > 0 && (len(s)-i)%3 == 0 {
			b.WriteByte(',')
		}
		b.WriteRune(c)
	}
	return b.String()
}

// escape keeps a message as plain text inside the Markdown page.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}
