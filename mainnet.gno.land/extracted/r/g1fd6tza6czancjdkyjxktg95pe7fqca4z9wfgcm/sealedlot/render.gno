package sealedlot

import (
	"chain/banker"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const realmPath = "/r/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot"

func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0") + " GNOT"
}

func short(a address) string {
	s := string(a)
	if len(s) > 14 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func blocksLeft(until, now int64) string {
	n := until - now
	if n == 1 {
		return "1 block left"
	}
	return strconv.FormatInt(n, 10) + " blocks left"
}

// Render shows the home page for "", one lot for "lot/<id>", and the credits
// of an address for "credits/<address>".
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "lot/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "lot/"))
		if err == nil {
			if l, err := house.Lot(id); err == nil {
				return renderLot(l)
			}
		}
		return "# Lot not found\n\n[All lots](" + realmPath + ")\n"
	case strings.HasPrefix(path, "credits/"):
		a := address(strings.TrimPrefix(path, "credits/"))
		return "# Credits\n\n" + string(a) + " can withdraw **" + gnot(house.Credit(a)) + "**.\n\n[Withdraw](" + realmPath + "$help&func=Withdraw) · [All lots](" + realmPath + ")\n"
	}
	return renderHome()
}

func solvency() string {
	have := banker.NewReadonlyBanker().GetCoins(realmAddress()).AmountOf(denom)
	owed := Owed()
	status := "solvent"
	if have < owed {
		status = "SHORT"
	}
	return "The realm holds **" + gnot(have) + "** and owes **" + gnot(owed) + "** (deposits on open lots plus unclaimed credits): " + status + ". Both figures are recomputed from chain state on every page view.\n"
}

func renderHome() string {
	now := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Sealed Lot\n\n")
	b.WriteString("Sealed-bid auctions on Gno.land. Bidders send a hash of their bid with a deposit, so nobody, the seller included, can see a bid until the reveal window. The highest bid wins and pays the second-highest price (a Vickrey auction), which makes bidding your true value the best strategy.\n\n")
	b.WriteString(solvency() + "\n")
	b.WriteString("## Lots\n\n")
	lots := house.Lots()
	if len(lots) == 0 {
		b.WriteString("No lots yet. [Open one](" + realmPath + "$help&func=Open).\n\n")
	} else {
		b.WriteString("| Lot | Title | Reserve | Bids | Status |\n|---|---|---|---|---|\n")
		for i := len(lots) - 1; i >= 0; i-- {
			l := lots[i]
			b.WriteString("| [#" + strconv.Itoa(l.ID) + "](" + realmPath + ":lot/" + strconv.Itoa(l.ID) + ") | " + escape(l.Title) + " | " + gnot(l.Reserve) + " | " + strconv.Itoa(len(l.Bids)) + " | " + status(l, now) + " |\n")
		}
		b.WriteString("\n[Open a lot](" + realmPath + "$help&func=Open)\n\n")
	}
	b.WriteString("## How to bid\n\n")
	b.WriteString("1. Pick an amount in ugnot and a random salt. Compute the commitment locally:\n\n")
	b.WriteString("   ```\n   printf '%s' '<lot id>:<your address>:<amount>:<salt>' | sha256sum\n   ```\n\n")
	b.WriteString("2. During the commit window call [Bid](" + realmPath + "$help&func=Bid) with the lot id and the commitment, and send a deposit of at least the amount. A deposit above the amount hides how much you bid.\n")
	b.WriteString("3. During the reveal window call [Reveal](" + realmPath + "$help&func=Reveal) with the amount and the salt. A bid that is never revealed cannot win, and its deposit is refunded.\n")
	b.WriteString("4. After the reveal window anyone can call [Settle](" + realmPath + "$help&func=Settle). Then call [Withdraw](" + realmPath + "$help&func=Withdraw) to collect your credits.\n\n")
	b.WriteString("Source: [rules package](/p/g1fd6tza6czancjdkyjxktg95pe7fqca4z9wfgcm/sealedlot) and [this realm](" + realmPath + "$source).\n")
	return b.String()
}

func status(l *sealedlot.Lot, now int64) string {
	switch l.PhaseAt(now) {
	case sealedlot.Commit:
		return "taking sealed bids, " + blocksLeft(l.CommitEnd, now)
	case sealedlot.Reveal:
		return "revealing, " + blocksLeft(l.RevealEnd, now)
	case sealedlot.Ended:
		return "ready to settle"
	}
	if l.Sold {
		return "sold for " + gnot(l.Price)
	}
	return "unsold"
}

func renderLot(l *sealedlot.Lot) string {
	now := runtime.ChainHeight()
	p := l.PhaseAt(now)
	var b strings.Builder
	b.WriteString("# Lot #" + strconv.Itoa(l.ID) + ": " + escape(l.Title) + "\n\n")
	b.WriteString("- Seller: " + string(l.Seller) + "\n")
	b.WriteString("- Reserve: " + gnot(l.Reserve) + "\n")
	b.WriteString("- Bids accepted through block " + strconv.FormatInt(l.CommitEnd, 10) + ", reveals through block " + strconv.FormatInt(l.RevealEnd, 10) + " (now " + strconv.FormatInt(now, 10) + ")\n")
	b.WriteString("- Status: " + status(l, now) + "\n\n")
	b.WriteString("## Bids\n\n")
	if len(l.Bids) == 0 {
		b.WriteString("No bids yet.\n\n")
	} else {
		b.WriteString("| Bidder | Deposit | Bid |\n|---|---|---|\n")
		for _, bd := range l.Bids {
			shown := "sealed"
			if bd.Revealed {
				shown = gnot(bd.Amount)
			} else if p == sealedlot.Ended || p == sealedlot.Settled {
				shown = "never revealed"
			}
			mark := ""
			if l.Sold && bd.Bidder == l.Winner {
				mark = " (winner)"
			}
			b.WriteString("| " + short(bd.Bidder) + mark + " | " + gnot(bd.Deposit) + " | " + shown + " |\n")
		}
		b.WriteString("\n")
	}
	switch p {
	case sealedlot.Commit:
		b.WriteString("[Place a sealed bid](" + realmPath + "$help&func=Bid&id=" + strconv.Itoa(l.ID) + ")\n")
	case sealedlot.Reveal:
		b.WriteString("[Reveal your bid](" + realmPath + "$help&func=Reveal&id=" + strconv.Itoa(l.ID) + ")\n")
	case sealedlot.Ended:
		b.WriteString("[Settle this lot](" + realmPath + "$help&func=Settle&id=" + strconv.Itoa(l.ID) + ")\n")
	default:
		if l.Sold {
			b.WriteString(short(l.Winner) + " won and paid " + gnot(l.Price) + ". [Withdraw credits](" + realmPath + "$help&func=Withdraw)\n")
		} else {
			b.WriteString("No revealed bid reached the reserve; every deposit is refundable. [Withdraw credits](" + realmPath + "$help&func=Withdraw)\n")
		}
	}
	b.WriteString("\n[All lots](" + realmPath + ")\n")
	return b.String()
}

// escape keeps a seller's title from adding Markdown structure to the page.
func escape(s string) string {
	return sanitize.InlineText(s)
}
