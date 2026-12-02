package house

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/sealedauction"
	"gno.land/p/nt/ufmt/v0"
)

func helpLink(fn string) string { return selfPath + "$help&func=" + fn }

// Render routes:
//
//	""          the auction board
//	"lot/<id>"  one auction
//	"how"       how sealed bidding works
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "how":
		return renderHow()
	case strings.HasPrefix(path, "lot/"):
		return renderLot(strings.TrimPrefix(path, "lot/"))
	}
	return "# 404\n\nNothing here. [Back to the board](" + selfPath + ")"
}

func renderBoard() string {
	var sb strings.Builder
	sb.WriteString("# 🔨 Hushbid — the quiet auction house\n\n")
	sb.WriteString("Sealed-bid auctions for GRC721 NFTs. Nobody sees a bid until the hammer is lifted. ")
	sb.WriteString("[How it works](" + selfPath + ":how)\n\n")

	if lotCount == 0 {
		sb.WriteString("_The tavern is quiet. No lots yet._\n")
		return sb.String()
	}
	now := time.Now()
	sb.WriteString("| Lot | Item | Mode | Reserve | Bids | Phase | Ends in |\n")
	sb.WriteString("|---|---|---|---|---|---|---|\n")
	n := 0
	lots.ReverseIterate("", "", func(_ string, v any) bool {
		lot := v.(*Lot)
		a := lot.Auction
		sb.WriteString(ufmt.Sprintf("| [#%s](%s:lot/%s) | %s | %s | %s | %d | %s | %s |\n",
			a.ID, selfPath, a.ID, itemName(lot), mode(a), gnot(a.Reserve), a.BidCount(),
			phaseBadge(a.Phase(now)), countdown(a, now)))
		n++
		return n >= DefaultPageItems
	})
	return sb.String()
}

func renderLot(id string) string {
	lot := GetLot(id)
	if lot == nil {
		return "# Unknown lot\n\n[Back to the board](" + selfPath + ")"
	}
	a := lot.Auction
	now := time.Now()
	ph := a.Phase(now)

	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Lot #%s — %s\n\n", a.ID, itemName(lot)))
	sb.WriteString(ufmt.Sprintf("**%s** · %s auction · reserve **%s**\n\n", phaseBadge(ph), mode(a), gnot(a.Reserve)))
	sb.WriteString(ufmt.Sprintf("- Collection: `%s`, token `%s`\n", lot.Collection, string(lot.TokenID)))
	sb.WriteString(ufmt.Sprintf("- Seller: %s\n", a.Seller))
	sb.WriteString(ufmt.Sprintf("- Commit closes: %s\n", a.CommitEnd.UTC().Format(time.RFC822)))
	sb.WriteString(ufmt.Sprintf("- Reveal closes: %s\n", a.RevealEnd.UTC().Format(time.RFC822)))
	sb.WriteString(ufmt.Sprintf("- Time left in phase: %s\n\n", countdown(a, now)))

	switch ph {
	case sealedauction.PhaseCommit:
		sb.WriteString("🤫 **Bids are sealed.** Use the Hushbid web helper to commit: it computes your hash locally and keeps your salt.\n\n")
	case sealedauction.PhaseReveal:
		sb.WriteString("🔓 **Reveal now** or lose 10% of your deposit: ")
		sb.WriteString("[Reveal](" + helpLink("Reveal") + "&auctionID=" + a.ID + ")\n\n")
		if who, amt, ok := a.Leading(); ok {
			sb.WriteString(ufmt.Sprintf("Leading so far: %s at %s\n\n", short(who), gnot(amt)))
		}
	case sealedauction.PhaseSettleable:
		sb.WriteString("⏳ Reveal is over. Anyone can [Settle](" + helpLink("Settle") + "&auctionID=" + a.ID + ").\n\n")
	case sealedauction.PhaseSettled:
		r := a.Result()
		if r.HasWinner {
			sb.WriteString(ufmt.Sprintf("## 🏆 SOLD to %s for %s\n\n", short(r.Winner), gnot(r.Price)))
		} else {
			sb.WriteString("## No sale — the NFT went back to the seller\n\n")
		}
		sb.WriteString(ufmt.Sprintf("Seller received %s (price + forfeited penalties). ", gnot(r.SellerProceeds)))
		sb.WriteString("Bidders: [Claim](" + helpLink("Claim") + "&auctionID=" + a.ID + ") your refund.\n\n")
	case sealedauction.PhaseCancelled:
		sb.WriteString("_Cancelled by the seller._\n\n")
	}

	if a.BidCount() > 0 {
		sb.WriteString("| # | Bidder | Deposit | Bid | Refund |\n|---|---|---|---|---|\n")
		a.IterateBids(func(b sealedauction.Bid) bool {
			bid := "🔒 sealed"
			if b.Revealed {
				bid = gnot(b.Amount)
			} else if ph == sealedauction.PhaseSettleable || ph == sealedauction.PhaseSettled {
				bid = "❌ not revealed"
			}
			refund := "—"
			if b.Claimed {
				refund = "claimed"
			}
			sb.WriteString(ufmt.Sprintf("| %d | %s | %s | %s | %s |\n", b.Seq, short(b.Bidder), gnot(b.Deposit), bid, refund))
			return false
		})
		sb.WriteString("\n_Deposits are public; bids are not. A deposit only tells you the bid is not higher than it._\n")
	}
	sb.WriteString("\n[← Board](" + selfPath + ")")
	return sb.String()
}

func renderHow() string {
	return `# How Hushbid works

1. **Commit.** You send ` + "`sha256(\"hushbid/v1|<lot>|<bid>|<salt>|<your address>\")`" + ` plus a deposit.
   Deposit *more* than your bid: deposits are public, so a deposit equal to the bid would give it away.
2. **Reveal.** After the commit window you send your bid and salt. The realm recomputes the hash.
   A bid higher than your deposit is rejected.
3. **Settle.** Anyone can close the auction. The highest bid wins; ties go to whoever committed first.
   In **Vickrey** mode the winner pays the *second* highest bid (or the reserve).
4. **Claim.** Everyone pulls their own refund. If you never revealed, 10% of your deposit goes to the seller.

Your address is inside the hash, so copying someone else's commitment gets you nothing.
No step loops over bidders: every action costs the same gas whether 2 or 50 people bid.

[← Board](` + selfPath + `)`
}

func itemName(lot *Lot) string {
	name := lot.Collection
	if i := strings.LastIndex(name, "."); i >= 0 {
		name = name[i+1:]
	}
	return name + " #" + string(lot.TokenID)
}

func mode(a *sealedauction.Auction) string {
	if a.Vickrey {
		return "Vickrey (2nd price)"
	}
	return "1st price"
}

func phaseBadge(p sealedauction.Phase) string {
	switch p {
	case sealedauction.PhaseCommit:
		return "🤫 commit"
	case sealedauction.PhaseReveal:
		return "🔓 reveal"
	case sealedauction.PhaseSettleable:
		return "⏳ awaiting settle"
	case sealedauction.PhaseSettled:
		return "🏆 settled"
	case sealedauction.PhaseCancelled:
		return "✖ cancelled"
	}
	return p.String()
}

func countdown(a *sealedauction.Auction, now time.Time) string {
	var end time.Time
	switch a.Phase(now) {
	case sealedauction.PhaseCommit:
		end = a.CommitEnd
	case sealedauction.PhaseReveal:
		end = a.RevealEnd
	default:
		return "—"
	}
	d := end.Sub(now).Round(time.Second)
	h := int(d.Hours())
	m := int(d.Minutes()) % 60
	if h > 0 {
		return ufmt.Sprintf("%dh %dm", h, m)
	}
	return ufmt.Sprintf("%dm %ds", m, int(d.Seconds())%60)
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1_000_000, 10)
	frac := u % 1_000_000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return whole + "." + f + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
