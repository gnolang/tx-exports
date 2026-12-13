// Package realmtap is Realm Tap's front page on gnoweb: what it is, the live
// state of its realms, and where to go next. It only reads the other realms.
package realmtap

import (
	"strings"
	"time"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcgnomes/v4"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v4"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcswap/v6"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcwall/v4"
)

// Package paths, rewritten to the deployed versions at deploy time.
const (
	relayPath  = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
	swapPath   = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcswap/v6"
	wallPath   = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcwall/v4"
	payPath    = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcpay/v4"
	gnomesPath = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcgnomes/v4"
	namesPath  = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcnames/v4"
	spvPath    = "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"

	webApp = "https://vubui6667.github.io/realm-tap/"
	repo   = "https://github.com/VuBui6667/realm-tap"

	// Rewritten at deploy time by scripts/deploy_onyx.sh (CHAIN_LABEL, BTC_MAINNET_RELAY).
	chainLabel      = "Gno.land mainnet"        // the Gno.land network these realms live on
	btcMainnetRelay = "" // a Bitcoin mainnet relay under the same namespace; "" when there is none
)

func Render(_ string) string {
	var b strings.Builder
	tip, _ := btcrelay.Tip()
	lowest, _ := btcrelay.Window()
	network := strings.TrimPrefix(btcrelay.Network(), "bitcoin-")
	open := strings.Count(btcswap.OrdersJSON("open", 100), `"id":`)
	settled := strings.Count(btcswap.OrdersJSON("filled", 100), `"id":`)
	_, posts := btcwall.Stats()
	invoices, paid := btcpay.Stats()
	minted, _ := btcgnomes.Minted()

	b.WriteString("# Realm Tap\n\n")
	b.WriteString("**Tap other chains from Gno realms.** Realm Tap is a Bitcoin light client written in Gno: ")
	b.WriteString("a realm that checks Bitcoin's proof-of-work itself, so any other realm can accept a real Bitcoin payment ")
	b.WriteString("without a bridge, a custodian, a multisig or an oracle.\n\n")
	b.WriteString("<gno-button href=\"" + webApp + "\" label=\"Open the web app\" />\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("### Bitcoin, verified on Gno\n")
	b.WriteString("Bitcoin " + network + " block **" + commas(tip) + "** is the relay's tip, checked " + ago(int64(btcrelay.TipTime())) +
		". It keeps " + commas(tip-lowest+1) + " headers and follows the chain with the most work.")
	if btcMainnetRelay != "" {
		b.WriteString(" A second relay follows [Bitcoin mainnet](" + mainnetRelay() + ") the same way.")
	}
	b.WriteString("\n\n")
	b.WriteString("<gno-button href=\"" + link(relayPath) + "\" label=\"Open the relay\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Any realm can take bitcoin\n")
	b.WriteString("**btcpay** opens an invoice for an exact amount and says when a Bitcoin payment proves it: **" + itoa(int(paid)) +
		"** of " + itoa(int(invoices)) + " invoices paid so far. A realm needs about three calls.\n\n")
	b.WriteString("<gno-button href=\"" + webApp + "#/build\" label=\"Build with btcpay\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Sats Gnomes\n")
	b.WriteString("GRC-721 gnomes paid in bitcoin, each drawn from the transaction that paid for it: **" + itoa(int(minted)) +
		"** minted. The collection never parses a Bitcoin transaction; btcpay does.\n\n")
	b.WriteString("<gno-button href=\"" + link(gnomesPath) + "\" label=\"See the gnomes\" variant=\"outline\" />\n")
	b.WriteString("</gno-columns>\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("### GNOT for bitcoin, no middleman\n")
	b.WriteString("Sellers lock GNOT, buyers pay bitcoin straight to the seller, and the realm releases the GNOT once it has " +
		"proven the payment. " + book(open, settled) + "\n\n")
	b.WriteString("<gno-button href=\"" + link(swapPath) + "\" label=\"Open the market\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### The Bitcoin wall\n")
	b.WriteString("Pay a few sats from any Bitcoin wallet and your message goes up, checked by the same light client. " +
		wallCount(posts) + "\n\n")
	b.WriteString("<gno-button href=\"" + link(wallPath) + "\" label=\"Write on the wall\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### Names paid in bitcoin\n")
	b.WriteString("A second btcpay example: register a name from gnoweb and pay for it in sats.\n\n")
	b.WriteString("<gno-button href=\"" + link(namesPath) + "\" label=\"Register a name\" variant=\"outline\" />\n")
	b.WriteString("</gno-columns>\n\n")

	if recent := btcwall.Recent(1); len(recent) > 0 {
		b.WriteString("> [!TIP] Latest on the wall\n> " + escape(recent[0].Message) + " — " + commas(recent[0].Sats) + " sats\n\n")
	}

	b.WriteString("## How a Bitcoin payment settles on Gno\n\n")
	b.WriteString("1. **Headers flow in.** Anyone submits Bitcoin block headers to the relay. It keeps one only if it links to " +
		"its parent, carries exactly the difficulty Bitcoin requires at that height, meets it, and has a timestamp past " +
		"the median of the eleven before.\n")
	b.WriteString("2. **Someone pays in bitcoin**, from any wallet, an exact amount that belongs to one invoice, order or post.\n")
	b.WriteString("3. **Anyone submits the payment**: the raw transaction and its Merkle proof. The realm parses the transaction " +
		"in Gno, checks the amount and address, and asks the relay whether the block is buried under enough work.\n")
	b.WriteString("4. **The realm acts**: btcpay marks the invoice paid and the gnome is minted, the swap releases GNOT, the wall " +
		"publishes the message. Nobody approves anything.\n\n")

	b.WriteString("> [!NOTE] Confirmations are counted by work\n")
	b.WriteString("> Bitcoin's test network allows free minimum-difficulty blocks, so counting blocks would let anyone fake " +
		"confirmations. The relay counts the proof-of-work on top of a payment instead.\n\n")

	b.WriteString("## What you are trusting\n\n")
	b.WriteString("Bitcoin's proof-of-work, the code of these realms (public, and fixed once deployed), and a starting " +
		"checkpoint you can compare with any block explorer. Not a custodian, not a multisig, not an oracle, and not the bot " +
		"that relays headers: it can delay a payout, never forge one.\n\n")
	b.WriteString("> [!WARNING] Hackathon software\n> Unaudited. Each swap order is capped at 1,000 GNOT.")
	if network != "mainnet" {
		b.WriteString(" The relay follows Bitcoin " + network + ", whose coins have no value: trade only test amounts.")
	}
	b.WriteString("\n\n")

	b.WriteString("## Everything, live on " + chainLabel + "\n\n")
	b.WriteString("| What | Where |\n|---|---|\n")
	b.WriteString("| Light-client package | [`" + link(spvPath) + "`](" + link(spvPath) + ") |\n")
	b.WriteString("| Relay, Bitcoin " + network + " | [`" + link(relayPath) + "`](" + link(relayPath) + ") |\n")
	if btcMainnetRelay != "" {
		b.WriteString("| Relay, Bitcoin mainnet (real headers) | [`" + mainnetRelay() + "`](" + mainnetRelay() + ") |\n")
	}
	b.WriteString("| btcpay: invoices for any realm | [`" + link(payPath) + "`](" + link(payPath) + ") |\n")
	b.WriteString("| Sats Gnomes (GRC-721, built on btcpay) | [`" + link(gnomesPath) + "`](" + link(gnomesPath) + ") |\n")
	b.WriteString("| Names (built on btcpay) | [`" + link(namesPath) + "`](" + link(namesPath) + ") |\n")
	b.WriteString("| GNOT ↔ BTC swap | [`" + link(swapPath) + "`](" + link(swapPath) + ") |\n")
	b.WriteString("| Bitcoin wall | [`" + link(wallPath) + "`](" + link(wallPath) + ") |\n")
	b.WriteString("| Web app | [" + strings.TrimPrefix(webApp, "https://") + "](" + webApp + ") |\n")
	b.WriteString("| Source code (MIT) | [" + strings.TrimPrefix(repo, "https://") + "](" + repo + ") |\n\n")
	b.WriteString("Bitcoin is the first tap. Next: Bitcoin Cash, Cosmos chains through IBC, and Ethereum once Gno has the " +
		"cryptography it needs.\n")
	return b.String()
}

// book describes the order book without leading with zeros.
func book(open, settled int) string {
	if open == 0 && settled == 0 {
		return "No orders on this version of the swap yet: be the first to list."
	}
	return "**" + itoa(open) + "** open, **" + itoa(settled) + "** settled."
}

func wallCount(posts uint64) string {
	switch posts {
	case 0:
		return "No paid messages on this version yet."
	case 1:
		return "**1** paid message so far."
	default:
		return "**" + commas(posts) + "** paid messages so far."
	}
}

// link turns a package path into a gnoweb link.
func link(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

// mainnetRelay sits under the same namespace as the testnet4 relay.
func mainnetRelay() string {
	parts := strings.Split(relayPath, "/") // gno.land, r, <namespace>, ...
	return "/r/" + parts[2] + "/" + btcMainnetRelay
}

func ago(unix int64) string {
	d := time.Now().Unix() - unix
	switch {
	case d < 90:
		return "just now"
	case d < 90*60:
		return itoa(int(d/60)) + " min ago"
	default:
		return itoa(int(d/3600)) + " h ago"
	}
}

func itoa(v int) string {
	if v < 0 {
		return "-" + commas(uint64(-v))
	}
	return commas(uint64(v))
}

// commas formats 1234567 as 1,234,567.
func commas(v uint64) string {
	if v == 0 {
		return "0"
	}
	var digits []byte
	for v > 0 {
		digits = append(digits, byte('0'+v%10))
		v /= 10
	}
	var b strings.Builder
	for i := len(digits) - 1; i >= 0; i-- {
		b.WriteByte(digits[i])
		if i > 0 && i%3 == 0 {
			b.WriteByte(',')
		}
	}
	return b.String()
}

// escape keeps user text as plain text inside the Markdown page.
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
