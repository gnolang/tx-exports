package gavel

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"
)

// Sortable views (Gno's sort package offers sort.Sort, not sort.Slice).

type auctionsByEnd []*Auction

func (s auctionsByEnd) Len() int { return len(s) }
func (s auctionsByEnd) Less(i, j int) bool {
	if s[i].EndHeight != s[j].EndHeight {
		return s[i].EndHeight < s[j].EndHeight
	}
	return s[i].ID < s[j].ID
}
func (s auctionsByEnd) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

type fameRow struct {
	addr   address
	amount int64
	count  int64
}

type fameByAmount []fameRow

func (s fameByAmount) Len() int { return len(s) }
func (s fameByAmount) Less(i, j int) bool {
	if s[i].amount != s[j].amount {
		return s[i].amount > s[j].amount
	}
	return s[i].addr.String() < s[j].addr.String()
}
func (s fameByAmount) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

type salesByAmount []Sale

func (s salesByAmount) Len() int { return len(s) }
func (s salesByAmount) Less(i, j int) bool {
	if s[i].Amount != s[j].Amount {
		return s[i].Amount > s[j].Amount
	}
	return s[i].AuctionID < s[j].AuctionID
}
func (s salesByAmount) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

// Render serves the auction house's pages in gnoweb:
//
//	""            the board: house stats + open auctions, ending soonest first
//	"auction/<id>" one auction: lore, current bid, how to bid
//	"hall"        the Hall of Fame: top winners, top sellers, biggest sales
//	"help"        how the house works, with exact gnokey commands
//
// All user-supplied text was sanitized at write time and is sanitized
// again here before it reaches the markdown output.
func Render(path string) string {
	switch {
	case path == "":
		return renderBoard()
	case path == "hall":
		return renderHall()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "auction/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "auction/"), 10, 64)
		if err != nil {
			return "# Gavel & Grail\n\nUnknown auction."
		}
		return renderAuction(id)
	default:
		return "# Gavel & Grail\n\nUnknown page. Try the [board](), the [Hall of Fame](hall) or [help](help)."
	}
}

func blocksLeft(a *Auction) int64 {
	left := a.EndHeight - runtime.ChainHeight()
	if left < 0 {
		return 0
	}
	return left
}

func statusLine(a *Auction) string {
	switch a.Status {
	case statusOpen:
		if runtime.ChainHeight() >= a.EndHeight {
			return "ended — awaiting settlement"
		}
		return "open"
	case statusSettled:
		return "settled"
	default:
		return "cancelled"
	}
}

func bidLine(a *Auction) string {
	if a.BidCount == 0 {
		return "no bids yet — opens at " + formatGNOT(a.StartBidUgnot)
	}
	return "current bid **" + formatGNOT(a.HighestBid) + "** by " + displayName(a.HighestBidder) +
		" · " + strconv.FormatInt(a.BidCount, 10) + " bid(s) · next bid ≥ " + formatGNOT(minNextBid(a))
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# 🔨 Gavel & Grail — the Tavern Auction House\n\n")
	b.WriteString("Treasures from every corner of the tavern, sold to the highest bidder — ")
	b.WriteString("escrowed on-chain, settled by the gavel, no bartender's discretion involved.\n\n")
	listed, settled, volume, tillAmt, patronCount := GetStats()
	b.WriteString("**House ledger:** " +
		strconv.FormatInt(listed, 10) + " treasures listed · " +
		strconv.FormatInt(settled, 10) + " settled · " +
		formatGNOT(volume) + " total volume · " +
		formatGNOT(tillAmt) + " in the fee till · " +
		strconv.FormatInt(patronCount, 10) + " patrons on record\n\n")
	b.WriteString("[Hall of Fame](hall) · [How the house works](help)\n\n")

	open := make([]*Auction, 0)
	recent := make([]*Auction, 0)
	for _, a := range auctions {
		if a.Status == statusOpen {
			open = append(open, a)
		}
	}
	for i := len(auctions) - 1; i >= 0 && len(recent) < 5; i-- {
		if auctions[i].Status != statusOpen {
			recent = append(recent, auctions[i])
		}
	}
	sort.Sort(auctionsByEnd(open))

	b.WriteString("## On the block now\n\n")
	if len(open) == 0 {
		b.WriteString("The block is empty. Be the first to put a treasure under the gavel — see [help](help).\n\n")
	}
	for _, a := range open {
		b.WriteString("### [" + sanitizeInline(a.Title) + "](auction/" + strconv.FormatInt(a.ID, 10) + ")\n\n")
		b.WriteString(bidLine(a) + " · **" + strconv.FormatInt(blocksLeft(a), 10) + " blocks left** · seller " + displayName(a.Seller) + "\n\n")
	}

	if len(recent) > 0 {
		b.WriteString("## Recently closed\n\n")
		for _, a := range recent {
			line := "- [#" + strconv.FormatInt(a.ID, 10) + " " + sanitizeInline(a.Title) + "](auction/" + strconv.FormatInt(a.ID, 10) + ") — " + statusLine(a)
			if a.BidCount > 0 {
				line += ", final bid " + formatGNOT(a.HighestBid)
			}
			b.WriteString(line + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("---\n\nEvery bid is escrowed in this realm and outbid bidders are refunded in the same transaction. ")
	b.WriteString("A bid in the final 10 blocks extends the auction by 10 blocks — snipers beware.\n")
	return b.String()
}

func renderAuction(id int64) string {
	if id < 1 || id >= nextID {
		return "# Gavel & Grail\n\nNo such auction. Back to the [board]()."
	}
	a := auctions[id-1]
	var b strings.Builder
	b.WriteString("# 🔨 Auction #" + strconv.FormatInt(a.ID, 10) + ": " + sanitizeInline(a.Title) + "\n\n")
	if a.Lore != "" {
		b.WriteString(sanitizeLore(a.Lore) + "\n\n")
	}
	b.WriteString("- **Status:** " + statusLine(a) + "\n")
	b.WriteString("- **Seller:** " + displayName(a.Seller) + "\n")
	b.WriteString("- **Opening bid:** " + formatGNOT(a.StartBidUgnot) + "\n")
	if a.BidCount > 0 {
		b.WriteString("- **Current bid:** " + formatGNOT(a.HighestBid) + " by " + displayName(a.HighestBidder) + "\n")
		b.WriteString("- **Bids so far:** " + strconv.FormatInt(a.BidCount, 10) + "\n")
		b.WriteString("- **Next bid must be at least:** " + formatGNOT(minNextBid(a)) + "\n")
	} else {
		b.WriteString("- **Current bid:** none yet\n")
	}
	b.WriteString("- **Ends at block:** " + strconv.FormatInt(a.EndHeight, 10) +
		" (" + strconv.FormatInt(blocksLeft(a), 10) + " blocks left)\n\n")

	switch a.Status {
	case statusOpen:
		if runtime.ChainHeight() >= a.EndHeight {
			b.WriteString("This auction has ended. Anyone may settle it: call **Settle** with id " + strconv.FormatInt(a.ID, 10) + " from the Actions tab.\n\n")
		} else {
			b.WriteString("**To bid:** open the Actions tab and call **Bid** with id " + strconv.FormatInt(a.ID, 10) +
				", attaching your bid in ugnot as the send amount — or use gnokey (see [help](help)). " +
				"If you are outbid, your coins come back in the same transaction as the winning-over bid.\n\n")
		}
	case statusSettled:
		if a.BidCount > 0 {
			b.WriteString("Sold to " + displayName(a.HighestBidder) + " for " + formatGNOT(a.HighestBid) + ". The gavel has fallen.\n\n")
		} else {
			b.WriteString("This auction closed without bids.\n\n")
		}
	case statusCancelled:
		b.WriteString("This auction was cancelled by its seller before any bid landed.\n\n")
	}
	b.WriteString("[Back to the board]() · [Hall of Fame](hall)\n")
	return b.String()
}

func renderHall() string {
	var b strings.Builder
	b.WriteString("# 🏆 Hall of Fame\n\n")

	bySpent := make([]fameRow, 0, len(patronOrder))
	byEarned := make([]fameRow, 0, len(patronOrder))
	for _, addr := range patronOrder {
		p := patrons[addr]
		if p.TotalSpent > 0 {
			bySpent = append(bySpent, fameRow{addr, p.TotalSpent, p.AuctionsWon})
		}
		if p.TotalEarned > 0 {
			byEarned = append(byEarned, fameRow{addr, p.TotalEarned, p.AuctionsSold})
		}
	}
	sort.Sort(fameByAmount(bySpent))
	sort.Sort(fameByAmount(byEarned))

	b.WriteString("## Biggest winners\n\n")
	if len(bySpent) == 0 {
		b.WriteString("No gavel has fallen yet.\n\n")
	}
	for i, r := range bySpent {
		if i >= 5 {
			break
		}
		b.WriteString(strconv.Itoa(i+1) + ". **" + displayName(r.addr) + "** — " +
			strconv.FormatInt(r.count, 10) + " treasure(s) won, " + formatGNOT(r.amount) + " spent\n")
	}
	b.WriteString("\n## Richest sellers\n\n")
	if len(byEarned) == 0 {
		b.WriteString("No gavel has fallen yet.\n\n")
	}
	for i, r := range byEarned {
		if i >= 5 {
			break
		}
		b.WriteString(strconv.Itoa(i+1) + ". **" + displayName(r.addr) + "** — " +
			strconv.FormatInt(r.count, 10) + " treasure(s) sold, " + formatGNOT(r.amount) + " earned\n")
	}

	big := make([]Sale, len(sales))
	copy(big, sales)
	sort.Sort(salesByAmount(big))
	b.WriteString("\n## Record sales\n\n")
	if len(big) == 0 {
		b.WriteString("No sales yet.\n\n")
	}
	for i, s := range big {
		if i >= 5 {
			break
		}
		b.WriteString(strconv.Itoa(i+1) + ". [" + sanitizeInline(s.Title) + "](auction/" + strconv.FormatInt(s.AuctionID, 10) + ") — **" +
			formatGNOT(s.Amount) + "** to " + displayName(s.Winner) + "\n")
	}
	b.WriteString("\n[Back to the board]()\n")
	return b.String()
}

func renderHelp() string {
	return `# How the house works

**Gavel & Grail** is an English auction house that lives entirely in this realm.
The coins never leave the chain: bids are held at the realm's own address until
the gavel falls.

## The rules

1. **List** — anyone can put a treasure under the gavel with ListTreasure:
   a title, a line of lore, an opening bid (min 0.001 GNOT) and a duration
   in blocks (20 to 500,000; a block is about 5 seconds).
2. **Bid** — attach your bid in ugnot as the send amount of a Bid call.
   The first bid must meet the opening price; later bids must beat the
   current bid by at least 1% (or 0.001 GNOT, whichever is larger).
   **If you are outbid, you are refunded in the same transaction.**
   The seller cannot bid on their own auction.
3. **Anti-sniping** — a bid landing in the final 10 blocks extends the
   auction by 10 blocks.
4. **Settle** — once the end block passes, anyone can call Settle. The
   seller receives the winning bid minus a **2% house fee**; the fee
   accrues to the house till, which only the keeper can withdraw.
   No bids? The auction just closes.
5. **Cancel** — the seller may cancel while there are no bids.

## With gnokey

List a treasure (500,000 ugnot = 0.5 GNOT opening bid, 2,000 blocks):

    gnokey maketx call -pkgpath "gno.land/r/<deployer>/gavel" -func ListTreasure \
      -args "The Doomhammer Stein" -args "It hums near orcs." \
      -args 500000 -args 2000 \
      -gas-fee 100000ugnot -gas-wanted 2000000 \
      -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

Bid 600,000 ugnot (0.6 GNOT) on auction 1:

    gnokey maketx call -pkgpath "gno.land/r/<deployer>/gavel" -func Bid \
      -args 1 -send 600000ugnot \
      -gas-fee 100000ugnot -gas-wanted 2000000 \
      -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>

Settle auction 1 after it ends: same shape, -func Settle, no -send.

Or skip the terminal: the **Actions tab** at the top of this page calls
every function from your wallet.

[Back to the board]() · [Hall of Fame](hall)
`
}
