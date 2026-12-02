// Package realmtap is Realm Tap's front page on gnoweb: what it is, the live
// state of its realms, and where to go next. It only reads the other realms.
package realmtap

import (
	"strings"
	"time"

	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcswap/v6"
	"gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcwall/v4"
)

// Package paths, rewritten to the deployed versions at deploy time.
const (
	relayPath = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcrelay/v2"
	swapPath  = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcswap/v6"
	wallPath  = "gno.land/r/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/testnet4/btcwall/v4"
	spvPath   = "gno.land/p/g1wfpq2adp2wyrylesqrqyxjnav5jjzcphf9clma/btcspv/v2"

	webApp = "https://vubui6667.github.io/realm-tap/"
	repo   = "https://github.com/VuBui6667/realm-tap"
)

func Render(_ string) string {
	var b strings.Builder
	tip, _ := btcrelay.Tip()
	lowest, _ := btcrelay.Window()
	network := strings.TrimPrefix(btcrelay.Network(), "bitcoin-")
	open := strings.Count(btcswap.OrdersJSON("open", 100), `"id":`)
	settled := strings.Count(btcswap.OrdersJSON("filled", 100), `"id":`)
	_, paid := btcwall.Stats()

	b.WriteString("# Realm Tap\n\n")
	b.WriteString("**Tap other chains from Gno realms.** Realm Tap is a Bitcoin light client written in Gno: ")
	b.WriteString("a realm that checks Bitcoin's proof-of-work itself, so any other realm can accept a real Bitcoin payment ")
	b.WriteString("without a bridge, a custodian, a multisig or an oracle.\n\n")
	b.WriteString("<gno-button href=\"" + webApp + "\" label=\"Open the web app\" />\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("### Bitcoin, verified on Gno\n")
	b.WriteString("Bitcoin " + network + " block **" + commas(tip) + "** is the relay's tip, checked " + ago(int64(btcrelay.TipTime())) +
		". It keeps " + commas(tip-lowest+1) + " headers and follows the chain with the most work.\n\n")
	b.WriteString("<gno-button href=\"" + link(relayPath) + "\" label=\"Open the relay\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### GNOT for bitcoin, no middleman\n")
	b.WriteString("**" + itoa(open) + "** open orders and **" + itoa(settled) + "** settled. Sellers lock GNOT, buyers pay bitcoin " +
		"straight to the seller, and the realm releases the GNOT once it has proven the payment.\n\n")
	b.WriteString("<gno-button href=\"" + link(swapPath) + "\" label=\"Open the market\" variant=\"outline\" />\n")
	b.WriteString("<gno-columns-sep />\n")
	b.WriteString("### A realm that takes bitcoin\n")
	b.WriteString("**" + commas(paid) + "** messages on the Bitcoin wall, each paid in sats from an ordinary Bitcoin wallet and " +
		"verified by the same light client.\n\n")
	b.WriteString("<gno-button href=\"" + link(wallPath) + "\" label=\"Write on the wall\" variant=\"outline\" />\n")
	b.WriteString("</gno-columns>\n\n")

	if recent := btcwall.Recent(1); len(recent) > 0 {
		b.WriteString("> [!TIP] Latest on the wall\n> " + escape(recent[0].Message) + " — " + commas(recent[0].Sats) + " sats\n\n")
	}

	b.WriteString("## How a Bitcoin payment settles on Gno\n\n")
	b.WriteString("1. **Headers flow in.** Anyone submits Bitcoin block headers to the relay. It keeps one only if it links to " +
		"its parent, carries exactly the difficulty Bitcoin requires at that height, meets it, and has a timestamp past " +
		"the median of the eleven before.\n")
	b.WriteString("2. **Someone pays in bitcoin**, from any wallet, an exact amount that belongs to one order or one post.\n")
	b.WriteString("3. **Anyone submits the payment**: the raw transaction and its Merkle proof. The realm parses the transaction " +
		"in Gno, checks the amount and address, and asks the relay whether the block is buried under enough work.\n")
	b.WriteString("4. **The realm acts**: the swap releases GNOT, the wall publishes the message. Nobody approves anything.\n\n")

	b.WriteString("> [!NOTE] Confirmations are counted by work\n")
	b.WriteString("> Bitcoin's test network allows free minimum-difficulty blocks, so counting blocks would let anyone fake " +
		"confirmations. The relay counts the proof-of-work on top of a payment instead.\n\n")

	b.WriteString("## What you are trusting\n\n")
	b.WriteString("Bitcoin's proof-of-work, the code of these realms (public, and fixed once deployed), and a starting " +
		"checkpoint you can compare with any block explorer. Not a custodian, not a multisig, not an oracle, and not the bot " +
		"that relays headers: it can delay a payout, never forge one.\n\n")
	b.WriteString("> [!WARNING] Hackathon software\n> Unaudited, on test networks only. Each swap order is capped at 1,000 GNOT.\n\n")

	b.WriteString("## Everything, live on Onyx\n\n")
	b.WriteString("| What | Where |\n|---|---|\n")
	b.WriteString("| Light-client package | [`" + strings.TrimPrefix(spvPath, "gno.land") + "`](" + link(spvPath) + ") |\n")
	b.WriteString("| Relay, Bitcoin " + network + " | [`" + link(relayPath) + "`](" + link(relayPath) + ") |\n")
	b.WriteString("| Relay, Bitcoin mainnet (real headers) | [`" + mainnetRelay() + "`](" + mainnetRelay() + ") |\n")
	b.WriteString("| GNOT ↔ BTC swap | [`" + link(swapPath) + "`](" + link(swapPath) + ") |\n")
	b.WriteString("| Bitcoin wall | [`" + link(wallPath) + "`](" + link(wallPath) + ") |\n")
	b.WriteString("| Web app | " + webApp + " |\n")
	b.WriteString("| Source code (MIT) | " + repo + " |\n\n")
	b.WriteString("Bitcoin is the first tap. Next: Bitcoin Cash, Cosmos chains through IBC, and Ethereum once Gno has the " +
		"cryptography it needs.\n")
	return b.String()
}

// link turns a package path into a gnoweb link.
func link(pkgPath string) string { return strings.TrimPrefix(pkgPath, "gno.land") }

// mainnetRelay sits under the same namespace as the testnet4 relay.
func mainnetRelay() string {
	parts := strings.Split(relayPath, "/") // gno.land, r, <namespace>, ...
	return "/r/" + parts[2] + "/btcrelay/v2"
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
