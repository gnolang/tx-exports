package gavel

import (
	"chain/markdown"
	"strconv"
	"strings"
	"time"
)

// Render is the realm's own website: gnoweb renders this markdown straight from
// chain state, so the auction house is readable without any frontend.
func Render(path string) string {
	now := time.Now().Unix()
	switch {
	case path == "":
		return renderIndex(now)
	case path == "json":
		return renderJSON()
	case strings.HasPrefix(path, "auction/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "auction/"), 10, 64)
		if err != nil {
			return "# Not found\n\nNo such auction.\n"
		}
		a, ok := byID[id]
		if !ok {
			return "# Not found\n\nNo such auction.\n"
		}
		return renderAuction(a, now)
	default:
		return "# Not found\n\n" + markdown.EscapeInline(path) + "\n"
	}
}

func renderIndex(now int64) string {
	var b strings.Builder
	b.WriteString("# Gavel\n\n")
	b.WriteString("Sealed-bid auctions on Gno.land. Bids are committed as hashes, opened after " +
		"the commit window closes, and the winner pays the **second-highest** bid.\n\n")
	b.WriteString("On a public chain an open auction is a race: the last bidder sees everyone " +
		"else's maximum. Sealing the bids is the only way to sell something at what it is " +
		"actually worth.\n\n")

	b.WriteString("## Auctions\n\n")
	if len(auctions) == 0 {
		b.WriteString("_No auctions yet._\n\n")
	} else {
		b.WriteString("| # | item | phase | reserve | sealed | revealed | ends (UTC) |\n")
		b.WriteString("|---|---|---|---|---|---|---|\n")
		for i := len(auctions) - 1; i >= 0; i-- {
			a := auctions[i]
			revealed := 0
			for _, bid := range a.Bids {
				if bid.Revealed {
					revealed++
				}
			}
			end := a.RevealEnd
			if !a.Settled && now < a.CommitEnd {
				end = a.CommitEnd
			}
			b.WriteString("| [" + strconv.FormatUint(a.ID, 10) + "](:" +
				"auction/" + strconv.FormatUint(a.ID, 10) + ")")
			b.WriteString(" | " + markdown.EscapeInline(a.Title))
			b.WriteString(" | " + phaseBadge(a.Phase(now)))
			b.WriteString(" | " + gnot(a.Reserve))
			b.WriteString(" | " + strconv.Itoa(len(a.Bids)))
			b.WriteString(" | " + strconv.Itoa(revealed))
			b.WriteString(" | " + stamp(end) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How a bid works\n\n")
	b.WriteString("1. Build a commitment: `sha256(\"<id>|<your address>|<amount in ugnot>|<salt>\")`, lowercase hex.\n")
	b.WriteString("2. `CommitBid(id, commitment)` sending exactly " + gnot(Bond) + " — the same bond for every bidder, " +
		"so the deposit cannot leak the bid.\n")
	b.WriteString("3. After the commit window closes, `RevealBid(id, amount, salt)` sending exactly `amount`.\n")
	b.WriteString("4. Anyone calls `Settle(id)` once the reveal window closes.\n\n")

	b.WriteString("### From a terminal\n\n")
	b.WriteString("```sh\n")
	b.WriteString("# commit (the bond is fixed at " + gnot(Bond) + ")\n")
	b.WriteString("gnokey maketx call -pkgpath " + PkgPath + " -func CommitBid \\\n")
	b.WriteString("  -args <id> -args <commitment> -send " + strconv.FormatInt(Bond, 10) + "ugnot ...\n\n")
	b.WriteString("# reveal (escrows the bid itself)\n")
	b.WriteString("gnokey maketx call -pkgpath " + PkgPath + " -func RevealBid \\\n")
	b.WriteString("  -args <id> -args <amount> -args <salt> -send <amount>ugnot ...\n")
	b.WriteString("```\n\n")

	b.WriteString("---\n\n")
	b.WriteString("Bond " + gnot(Bond) + " · reserve is the seller's own bid, so a lone bidder pays it · " +
		"an unrevealed commitment forfeits its bond to the seller · after settlement the realm holds zero.\n")
	return b.String()
}

func renderAuction(a *Auction, now int64) string {
	var b strings.Builder
	ph := a.Phase(now)

	b.WriteString("# " + markdown.EscapeInline(a.Title) + "\n\n")
	b.WriteString(phaseBadge(ph) + " · auction #" + strconv.FormatUint(a.ID, 10) + "\n\n")
	if a.Description != "" {
		b.WriteString(markdown.EscapeInline(markdown.NormalizeBreaks(a.Description)) + "\n\n")
	}

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| seller | `" + shortAddr(a.Seller) + "` |\n")
	b.WriteString("| reserve | " + gnot(a.Reserve) + " |\n")
	b.WriteString("| bond | " + gnot(Bond) + " |\n")
	b.WriteString("| commits close | " + stamp(a.CommitEnd) + " |\n")
	b.WriteString("| reveals close | " + stamp(a.RevealEnd) + " |\n")
	if ph == "committing" {
		b.WriteString("| left to commit | " + duration(a.CommitEnd-now) + " |\n")
	} else if ph == "revealing" {
		b.WriteString("| left to reveal | " + duration(a.RevealEnd-now) + " |\n")
	}
	b.WriteString("\n")

	if a.Settled {
		b.WriteString("## Result\n\n")
		if a.Sold {
			b.WriteString("**Sold** to `" + shortAddr(a.Winner) + "` for **" + gnot(a.Price) + "**.\n\n")
			if wb := a.bidOf(a.Winner); wb != nil && wb.Revealed {
				b.WriteString("The winner committed " + gnot(wb.Amount) + " and pays " + gnot(a.Price) +
					", because the price is the **second-highest** qualifying bid, not the highest. " +
					"That is the rule that makes bidding your true value safe: you cannot overpay, and " +
					"shading your bid only loses auctions you would have won.\n\n")
			}
		} else {
			b.WriteString("**Unsold** — no revealed bid reached the reserve of " + gnot(a.Reserve) + ".\n\n")
		}
		if a.Forfeited > 0 {
			b.WriteString("Unrevealed commitments forfeited " + gnot(a.Forfeited) + " in bonds to the seller.\n\n")
		}
	}

	revealed := 0
	for _, bid := range a.Bids {
		if bid.Revealed {
			revealed++
		}
	}

	b.WriteString("## Sealed commitments (" + strconv.Itoa(len(a.Bids)) + ")\n\n")
	if len(a.Bids) == 0 {
		b.WriteString("_Nobody has committed yet._\n\n")
	} else {
		b.WriteString("| bidder | commitment | state |\n|---|---|---|\n")
		for _, bid := range a.Bids {
			state := "sealed"
			if bid.Revealed {
				state = "revealed"
			}
			b.WriteString("| `" + shortAddr(bid.Bidder) + "` | `" + bid.Commitment[0:16] + "…` | " + state + " |\n")
		}
		b.WriteString("\n")
		b.WriteString("A commitment is the first 16 hex characters of the hash; the bid behind it is " +
			"not recoverable from this page" + sealNote(a, now) + ".\n\n")
	}

	if revealed > 0 {
		b.WriteString("## Revealed bids (" + strconv.Itoa(revealed) + ")\n\n")
		b.WriteString("| bidder | bid |\n|---|---|\n")
		for _, bid := range a.Bids {
			if !bid.Revealed {
				continue
			}
			mark := ""
			if a.Settled && bid.Bidder == a.Winner {
				mark = " — winner"
			}
			if bid.Amount < a.Reserve {
				mark = " — below reserve"
			}
			b.WriteString("| `" + shortAddr(bid.Bidder) + "` | " + gnot(bid.Amount) + mark + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Verify\n\n")
	b.WriteString("The chain checks each reveal by rebuilding `sha256(\"" +
		strconv.FormatUint(a.ID, 10) + "|<bidder>|<amount>|<salt>\")` and comparing it to the stored " +
		"commitment, byte for byte. Everything below is derived from those hashes:\n\n")
	b.WriteString("- the winner is the highest revealed bid that clears the reserve\n")
	b.WriteString("- the price is the second-highest such bid, or the reserve\n")
	b.WriteString("- an unrevealed commitment pays its bond to the seller\n")
	b.WriteString("- after settlement the realm's balance is exactly zero\n\n")

	b.WriteString("[← all auctions](:)\n")
	return b.String()
}

// sealNote explains when the sealed bids become readable.
func sealNote(a *Auction, now int64) string {
	if a.Settled {
		return ": the owner of a commitment that was never revealed is known, its amount is not"
	}
	if now < a.CommitEnd {
		return " until the commit window closes"
	}
	return ""
}

func renderJSON() string {
	var b strings.Builder
	now := time.Now().Unix()
	b.WriteString(`{"now":` + strconv.FormatInt(now, 10) + `,"bond":` + strconv.FormatInt(Bond, 10))
	b.WriteString(`,"auctions":[`)
	for i, a := range auctions {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + strconv.FormatUint(a.ID, 10))
		b.WriteString(`,"seller":"` + a.Seller.String() + `"`)
		b.WriteString(`,"title":` + quote(a.Title))
		b.WriteString(`,"description":` + quote(a.Description))
		b.WriteString(`,"reserve":` + strconv.FormatInt(a.Reserve, 10))
		b.WriteString(`,"bond":` + strconv.FormatInt(Bond, 10))
		b.WriteString(`,"commitEnd":` + strconv.FormatInt(a.CommitEnd, 10))
		b.WriteString(`,"revealEnd":` + strconv.FormatInt(a.RevealEnd, 10))
		b.WriteString(`,"phase":"` + a.Phase(now) + `"`)
		b.WriteString(`,"sold":` + strconv.FormatBool(a.Sold))
		b.WriteString(`,"settled":` + strconv.FormatBool(a.Settled))
		if a.Winner.String() != "" {
			b.WriteString(`,"winner":"` + a.Winner.String() + `"`)
		}
		b.WriteString(`,"price":` + strconv.FormatInt(a.Price, 10))
		b.WriteString(`,"forfeited":` + strconv.FormatInt(a.Forfeited, 10))
		b.WriteString(`,"bids":[`)
		for j, bid := range a.Bids {
			if j > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"bidder":"` + bid.Bidder.String() + `"`)
			b.WriteString(`,"commitment":"` + bid.Commitment + `"`)
			b.WriteString(`,"revealed":` + strconv.FormatBool(bid.Revealed))
			if bid.Revealed {
				b.WriteString(`,"amount":` + strconv.FormatInt(bid.Amount, 10))
			}
			b.WriteString("}")
		}
		b.WriteString("]}")
	}
	b.WriteString("]}")
	return b.String()
}

// ---------------------------------------------------------------- formatting

func phaseBadge(phase string) string {
	switch phase {
	case "committing":
		return "**committing**"
	case "revealing":
		return "**revealing**"
	case "settling":
		return "**ready to settle**"
	case "sold":
		return "**sold**"
	default:
		return "**unsold**"
	}
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

func gnot(ugnot int64) string {
	if ugnot == 0 {
		return "0 GNOT"
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	for len(f) > 1 && f[len(f)-1] == '0' {
		f = f[:len(f)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func stamp(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04")
}

func duration(sec int64) string {
	if sec <= 0 {
		return "0s"
	}
	d := sec / 86400
	h := (sec % 86400) / 3600
	m := (sec % 3600) / 60
	s := sec % 60
	switch {
	case d > 0:
		return strconv.FormatInt(d, 10) + "d " + strconv.FormatInt(h, 10) + "h"
	case h > 0:
		return strconv.FormatInt(h, 10) + "h " + strconv.FormatInt(m, 10) + "m"
	case m > 0:
		return strconv.FormatInt(m, 10) + "m " + strconv.FormatInt(s, 10) + "s"
	default:
		return strconv.FormatInt(s, 10) + "s"
	}
}

// quote renders s as a JSON string.
func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if r < 0x20 {
				b.WriteString(`\u00`)
				const hexd = "0123456789abcdef"
				b.WriteByte(hexd[(r>>4)&0xF])
				b.WriteByte(hexd[r&0xF])
			} else {
				b.WriteRune(r)
			}
		}
	}
	b.WriteByte('"')
	return b.String()
}
