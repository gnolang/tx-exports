package veilbid

import (
	"strconv"
	"strings"

	"chain/runtime/unsafe"
)

// fallbackPath is used only when the realm renders outside a realm frame, such
// as from a unit test helper.
const fallbackPath = "gno.land/r/simsue/veilbid"

// renderedBids caps the bid list on one page so a busy auction still loads.
const renderedBids = 40

// selfLink is the gnoweb prefix of this realm, such as /r/simsue/veilbid.
func selfLink() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return "/" + strings.TrimPrefix(p, "gno.land/")
}

// Render is the whole UI of the realm. gnoweb calls it with the path after the
// realm: "" is the board, "auction/1" is one auction, "how" explains the rules.
func Render(path string) string {
	switch {
	case path == "" || path == "/":
		return renderHome()
	case path == "how":
		return renderHow()
	case strings.HasPrefix(path, "auction/"):
		id, ok := parsePositive(strings.TrimPrefix(path, "auction/"))
		if !ok || id < 1 || id > len(auctions) {
			return renderNotFound(path)
		}
		return renderAuction(auctions[id-1])
	}
	return renderNotFound(path)
}

// phase names the window the auction is in right now.
func phase(a *Auction) string {
	if a.Status != StatusOpen {
		return a.Status
	}
	h := clock()
	switch {
	case h < a.CommitEnd():
		return "commit open"
	case h < a.RevealEnd():
		return "reveal open"
	default:
		return "ready to settle"
	}
}

// blocksLeft formats the distance to a height.
func blocksLeft(h int64, end int64) string {
	if h >= end {
		return "closed"
	}
	return strconv.FormatInt(end-h, 10) + " blocks"
}

func renderHome() string {
	var b strings.Builder
	h := clock()
	b.WriteString("# 🔒 Veilbid\n\n")
	b.WriteString("**Sealed bids, opened in public.** Post `sha256(price|salt)` while bidding is open, ")
	b.WriteString("reveal the price afterwards, and let the realm pick the winner. ")
	b.WriteString("Until the reveal window, the price exists only on the bidder's machine.\n\n")
	b.WriteString("[How it works](" + selfLink() + ":how) · [Contracts](#calling-it)\n\n")

	b.WriteString("## Auctions\n\n")
	if len(auctions) == 0 {
		b.WriteString("_No auctions yet. The first seller sets the tone._\n\n")
	} else {
		b.WriteString("| # | item | reserve | bids | sealed | phase |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, a := range auctions {
			b.WriteString("| [" + strconv.Itoa(a.ID) + "](" + selfLink() + ":auction/" + strconv.Itoa(a.ID) + ") ")
			b.WriteString("| " + mdEscape(a.Item))
			b.WriteString(" | " + ugnot(a.Reserve))
			b.WriteString(" | " + strconv.Itoa(len(a.Bids)))
			b.WriteString(" | " + strconv.Itoa(a.sealedCount()))
			b.WriteString(" | " + phase(a) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Calling it\n\n")
	b.WriteString("```\n")
	b.WriteString("# seal a bid of 5 GNOT (the salt is yours to choose)\n")
	b.WriteString("gnokey maketx call ... -pkgpath " + pkgPath() + " -func Commit \\\n")
	b.WriteString("  -args <auction-id> -args <sha256(\"5000000|my-salt\")> -send 100ugnot\n\n")
	b.WriteString("# open it during the reveal window\n")
	b.WriteString("gnokey maketx call ... -func Reveal -args <auction-id> -args 5000000 -args my-salt\n")
	b.WriteString("```\n\n")
	b.WriteString("<sub>" + strconv.Itoa(len(auctions)) + " auctions · height " + strconv.FormatInt(h, 10) + " · ugnot</sub>\n")
	return b.String()
}

func renderAuction(a *Auction) string {
	var b strings.Builder
	h := clock()

	b.WriteString("# 🔒 " + mdEscape(a.Item) + "\n\n")
	b.WriteString("**[auction " + strconv.Itoa(a.ID) + "](" + selfLink() + ")** · seller `" + ShortAddr(a.Seller) + "` · ")
	b.WriteString("**" + phase(a) + "**\n\n")
	if a.Terms != "" {
		b.WriteString(mdEscape(a.Terms) + "\n\n")
	}

	b.WriteString("| field | value |\n| --- | --- |\n")
	b.WriteString("| reserve | " + ugnot(a.Reserve) + " |\n")
	b.WriteString("| bid bond | " + ugnot(a.Bond) + " |\n")
	b.WriteString("| commits close | height " + strconv.FormatInt(a.CommitEnd(), 10) + " (" + blocksLeft(h, a.CommitEnd()) + ") |\n")
	b.WriteString("| reveals close | height " + strconv.FormatInt(a.RevealEnd(), 10) + " (" + blocksLeft(h, a.RevealEnd()) + ") |\n")
	b.WriteString("| payment window | " + strconv.FormatInt(a.PayBlocks, 10) + " blocks |\n")
	b.WriteString("| bids | " + strconv.Itoa(len(a.Bids)) + " (" + strconv.Itoa(a.sealedCount()) + " sealed) |\n")
	if a.Defaults > 0 {
		b.WriteString("| defaults | " + strconv.Itoa(a.Defaults) + " |\n")
	}
	b.WriteString("\n")

	switch a.Status {
	case StatusAwarded:
		b.WriteString("## Winner\n\n`" + ShortAddr(a.Winner) + "` at **" + ugnot(a.Price) + "** — ")
		b.WriteString("payment due by height " + strconv.FormatInt(a.PayEnd, 10) + ".\n\n")
	case StatusSold:
		b.WriteString("## Sold\n\n`" + ShortAddr(a.Winner) + "` paid **" + ugnot(a.Price) + "**.\n\n")
	case StatusUnsold:
		b.WriteString("## Unsold\n\nNo revealed bid met the reserve. Every honest bond went back to its bidder.\n\n")
	case StatusCancelled:
		b.WriteString("## Cancelled\n\nThe seller withdrew this auction before any bid arrived.\n\n")
	}

	b.WriteString("## Bids\n\n")
	if len(a.Bids) == 0 {
		b.WriteString("_No bids yet._\n\n")
	} else {
		shown := 0
		b.WriteString("| # | bidder | commitment | price | state |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for _, bid := range a.Bids {
			if shown >= renderedBids {
				b.WriteString("\n_" + strconv.Itoa(len(a.Bids)-shown) + " more bids not shown._\n\n")
				break
			}
			shown++
			price := "—"
			state := "sealed"
			if bid.Revealed {
				price = ugnot(bid.Price)
				state = "revealed"
				if bid.Price < a.Reserve {
					state = "below reserve"
				}
			}
			if bid.Forfeited {
				state = "forfeited (never revealed)"
			}
			if bid.Defaulted {
				state = "defaulted"
			}
			b.WriteString("| " + strconv.Itoa(bid.Index) + " | `" + ShortAddr(bid.Bidder) + "` | `" + trunc(bid.Commitment, 14) + "…` | ")
			b.WriteString(price + " | " + state + " |\n")
		}
		b.WriteString("\n")
	}

	// A ranked view is only shown once the auction is decided; publishing it
	// while bidding is live would leak the order of the sealed field.
	if a.Status != StatusOpen {
		if rs := ranked(a); len(rs) > 0 {
			b.WriteString("## Ranking\n\n")
			for i, r := range rs {
				b.WriteString(strconv.Itoa(i+1) + ". `" + ShortAddr(r.Bidder) + "` — " + ugnot(r.Price) + "\n")
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("---\n\n")
	b.WriteString("[← all auctions](" + selfLink() + ") · [how it works](" + selfLink() + ":how)\n")
	return b.String()
}

func renderHow() string {
	var b strings.Builder
	b.WriteString("# How Veilbid works\n\n")
	b.WriteString("[← auctions](" + selfLink() + ")\n\n")
	b.WriteString("## The problem with a public bid\n\n")
	b.WriteString("In an ordinary on-chain auction every bid is a visible transaction. ")
	b.WriteString("The first bid sets a floor the whole market can see, and whoever bids last can win by one unit ")
	b.WriteString("without ever naming a price they would have paid. A seller also learns the demand curve and can ")
	b.WriteString("re-run the sale later.\n\n")
	b.WriteString("## Commit, reveal, settle\n\n")
	b.WriteString("1. **Commit** — while the commit window is open, a bidder posts `sha256(price|salt)` with the bid bond. ")
	b.WriteString("The number stays off-chain; the chain keeps a hash that cannot be read back.\n")
	b.WriteString("2. **Reveal** — after the commit window closes, the bidder posts the price and the salt. ")
	b.WriteString("The realm recomputes the hash; a mismatch is rejected and the bid stays sealed.\n")
	b.WriteString("3. **Settle** — the seller closes the auction. The highest revealed bid at or above the reserve wins; ")
	b.WriteString("equal prices go to whoever revealed first, which anyone can check against the heights on this page.\n")
	b.WriteString("4. **Pay** — the winner sends the price and the realm forwards it to the seller in the same transaction.\n\n")
	b.WriteString("## What the bond does\n\n")
	b.WriteString("A sealed bid that is never revealed is worse than no bid: it hides how much competition there was. ")
	b.WriteString("So the bond is returned to every bidder who reveals honestly and forfeited to the seller by every bidder ")
	b.WriteString("who does not. Walking away costs exactly the bond, which is why the seller sets it above zero.\n\n")
	b.WriteString("## What this realm does not do\n\n")
	b.WriteString("- It does not hold the winning price: payment is forwarded to the seller in the paying call.\n")
	b.WriteString("- It does not know whether the item exists or was delivered. Escrow for goods is a different realm; ")
	b.WriteString("Veilbid settles the price, not the parcel.\n")
	b.WriteString("- It cannot stop a bidder from revealing a *different* price than they intended: the hash binds them ")
	b.WriteString("only to what they committed, so the salt must stay secret until the reveal window.\n")
	return b.String()
}

func renderNotFound(path string) string {
	return "# Not found\n\nNothing at `" + mdEscape(path) + "`.\n\n[← auctions](" + selfLink() + ")\n"
}

// pkgPath is the deployed path, used in the calling examples.
func pkgPath() string {
	p := fallbackPath
	if cur := unsafe.CurrentRealm().PkgPath(); cur != "" {
		p = cur
	}
	return p
}

// ugnot formats an amount with its denomination.
func ugnot(n int64) string {
	return strconv.FormatInt(n, 10) + " ugnot"
}

// trunc shortens s to max characters and appends an ellipsis.
func trunc(s string, max int) string {
	if len(s) <= max {
		return s
	}
	return s[:max] + "…"
}

// mdEscape keeps user text from breaking the Markdown table it sits in.
func mdEscape(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return s
}

// parsePositive reads a decimal id.
func parsePositive(s string) (int, bool) {
	if s == "" {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	n, err := strconv.Atoi(s)
	if err != nil || n < 1 {
		return 0, false
	}
	return n, true
}
