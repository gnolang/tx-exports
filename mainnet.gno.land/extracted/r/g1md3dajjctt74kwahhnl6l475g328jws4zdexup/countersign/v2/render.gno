package countersign

import (
	"strconv"
	"strings"
)

// Render returns the realm's pages as markdown: the home page (/), one page
// per deal (/deal/<id>), and the method reference (/docs). No CSS, no
// images; hierarchy comes from headings, tables, and fenced code blocks so
// hashes stay copyable.
func Render(path string) string {
	switch {
	case path == "/" || path == "":
		return renderHome()
	case path == "/docs":
		return renderDocs()
	case strings.HasPrefix(path, "/deal/"):
		return renderDeal(strings.TrimPrefix(path, "/deal/"))
	default:
		return "# Not found\n\n[Back to all deals](/)\n"
	}
}

// formatGNOT renders a ugnot amount as GNOT, e.g. 120000000 -> "120 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func statusText(d *Deal) string {
	switch d.Status {
	case Awaiting:
		return "Awaiting"
	case Matched:
		return "Refused at byte " + strconv.Itoa(d.FirstDiff)
	case Released:
		return "Released"
	case Refunded:
		return "Refunded"
	default:
		return "Unknown"
	}
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 8 {
		return s
	}
	return s[:5] + "…"
}

func renderHome() string {
	out := "# Countersign\n\n"
	out += "Escrow that pays when the documents agree.\n\n"
	out += "Funds lock here until both parties submit a document. Identical hashes release\n"
	out += "payment. Anything else does not, and the refusal is recorded.\n\n"
	out += "## How it works\n\n"
	out += "1. The buyer opens a deal and submits the hash of their document.\n"
	out += "2. The seller submits the hash of what they believe was delivered.\n"
	out += "3. If the two are identical, the seller is paid.\n"
	out += "4. If not, nothing moves, and the deal can be refunded after expiry.\n\n"
	out += "## Open deals\n\n"
	if len(deals) == 0 {
		out += "No deals yet. Open one and lock the funds.\n\n"
	} else {
		out += "| # | Amount | Status | Buyer | Expires at height |\n"
		out += "|---|---|---|---|---|\n"
		shown := 0
		for i := len(deals) - 1; i >= 0 && shown < 10; i-- {
			d := deals[i]
			out += "| [" + strconv.FormatUint(d.ID, 10) + "](/deal/" + strconv.FormatUint(d.ID, 10) + ") | " + formatGNOT(d.Amount) + " | " + statusText(d) + " | " + shortAddr(d.Buyer) + " | " + strconv.FormatInt(d.ExpiryHeight, 10) + " |\n"
			shown++
		}
		out += "\n"
	}
	out += "## Try it\n\n"
	out += "    gnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 \\\n"
	out += "      -func Open -args \"g1seller\" -args \"a3f1...64chars\" -args \"86400\" \\\n"
	out += "      -send \"120000000ugnot\" -gas-fee 1000000ugnot -gas-wanted 5000000 \\\n"
	out += "      -broadcast -chainid onyx-1\n\n"
	out += "MIT licensed. Testnet only.\n"
	return out
}

func renderDeal(idStr string) string {
	id, err := strconv.ParseUint(idStr, 10, 64)
	if err != nil {
		return "# Not found\n\n[Back to all deals](/)\n"
	}
	var d *Deal
	for _, dd := range deals {
		if dd.ID == id {
			d = dd
			break
		}
	}
	if d == nil {
		return "# Not found\n\n[Back to all deals](/)\n"
	}
	out := "# Deal " + strconv.FormatUint(d.ID, 10) + "\n\n"
	out += "**Status:** " + statusText(d) + "\n"
	out += "**Amount:** " + formatGNOT(d.Amount) + "\n"
	out += "**Buyer:** " + string(d.Buyer) + "\n"
	out += "**Seller:** " + string(d.Seller) + "\n"
	out += "**Expires at height:** " + strconv.FormatInt(d.ExpiryHeight, 10) + "\n\n"
	out += "## Buyer document\n\n"
	out += "```\n" + d.BuyerHash + "\n```\n\n"
	out += "## Seller document\n\n"
	if d.SellerHash == "" {
		out += "not submitted\n\n"
	} else {
		out += "```\n" + d.SellerHash + "\n```\n\n"
	}
	switch d.Status {
	case Matched:
		out += "## Result\n\n"
		out += "**Refused.** The documents differ at byte " + strconv.Itoa(d.FirstDiff) + ".\n\n"
		out += "Buyer and seller are identical for the first " + strconv.Itoa(d.FirstDiff) + " bytes, then diverge. No release\n"
		out += "is possible for this pair.\n\n"
	case Released:
		out += "## Result\n\n"
		out += "**Released.** Paid " + formatGNOT(d.Amount) + " to " + string(d.Seller) + " at height " + strconv.FormatInt(d.ReleasedAt, 10) + ".\n\n"
	case Refunded:
		out += "## Result\n\n"
		out += "**Refunded.** Returned " + formatGNOT(d.Amount) + " to the buyer.\n\n"
	default:
		out += "## Release\n\n"
		out += "Not possible until both documents are present and identical.\n\n"
	}
	out += "[Back to all deals](/)\n"
	return out
}

func renderDocs() string {
	out := "# Countersign — Method reference\n\n"
	out += "All amounts are in ugnot (1 GNOT = 1,000,000 ugnot). Expiry is a block\n"
	out += "height, never a timestamp. Four methods only.\n\n"
	out += "## Open\n\n"
	out += "```\nfunc Open(cur realm, seller address, buyerHash string, expiryBlocks int64)\n```\n\n"
	out += "Opens a deal. The caller is the buyer; the ugnot sent with the call is\n"
	out += "locked in the realm.\n\n"
	out += "- `buyerHash` must be 64 lowercase hex characters: otherwise \"hash must be 64 hex characters\" (wrong length) or \"hash must be lowercase hex\" (bad character).\n"
	out += "- `expiryBlocks` must be between 1 and 2592000: otherwise \"expiry out of range\".\n"
	out += "- `seller` must not be the buyer: otherwise \"cannot open a deal with yourself\".\n"
	out += "- The call must carry ugnot: otherwise \"no funds attached\".\n"
	out += "- Emits `DealOpened` with `id`, `buyer`, `seller`, `amount`.\n\n"
	out += "```\ngnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 -func Open -args \"g1seller\" -args \"a3f1...64chars\" -args \"86400\" -send \"120000000ugnot\" -gas-fee 1000000ugnot -gas-wanted 5000000 -broadcast -chainid onyx-1\n```\n\n"
	out += "## Release\n\n"
	out += "```\nfunc Release(cur realm, id uint64, sellerHash string) string\n```\n\n"
	out += "Pays the seller when the submitted hash is byte-identical to the buyer's hash.\n\n"
	out += "- Only the seller can release: otherwise \"only the seller can release\".\n"
	out += "- The deal must be awaiting or refused: otherwise \"deal is already closed\".\n"
	out += "- `sellerHash` must be 64 lowercase hex characters: otherwise \"hash must be 64 hex characters\".\n"
	out += "- If the hashes differ, the seller hash and the first differing byte are recorded on the deal, a `ReleaseRefused` event is emitted, and the call returns \"hashes differ at byte N\". The transaction succeeds, so the refusal is on chain.\n"
	out += "- If they match, the locked amount is sent to the seller, a `DealReleased` event is emitted, and the call returns \"released\".\n\n"
	out += "```\ngnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 -func Release -args \"1\" -args \"a3f1...64chars\" -gas-fee 1000000ugnot -gas-wanted 5000000 -broadcast -chainid onyx-1\n```\n\n"
	out += "## Refund\n\n"
	out += "```\nfunc Refund(cur realm, id uint64)\n```\n\n"
	out += "Returns the locked funds to the buyer after expiry.\n\n"
	out += "- Only the buyer can refund: otherwise \"only the buyer can refund\".\n"
	out += "- The deal must not be released or refunded: otherwise \"deal is already closed\".\n"
	out += "- The current block height must be past the deal's expiry height: otherwise \"expiry has not passed\".\n"
	out += "- Emits `DealRefunded`.\n\n"
	out += "```\ngnokey maketx call KEY -pkgpath gno.land/r/g1md3dajjctt74kwahhnl6l475g328jws4zdexup/countersign/v2 -func Refund -args \"1\" -gas-fee 1000000ugnot -gas-wanted 5000000 -broadcast -chainid onyx-1\n```\n\n"
	out += "## Render\n\n"
	out += "```\nfunc Render(path string) string\n```\n\n"
	out += "Returns the realm's pages as markdown. `/` lists the ten most recent deals,\n"
	out += "`/deal/<id>` shows one deal, `/docs` is this page. Any deal is readable by\n"
	out += "anyone, with no wallet and no login.\n"
	return out
}
