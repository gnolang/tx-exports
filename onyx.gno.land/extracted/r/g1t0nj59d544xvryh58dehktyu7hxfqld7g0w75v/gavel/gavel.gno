// Package gavel is "Gavel & Grail", the Gnome Tavern's auction house:
// a fully on-chain English auction realm on Gno.land, built for the
// Gnome Tavern Hackathon (DoraHacks).
//
// Anyone can put a tavern treasure under the gavel. Bids are escrowed in
// native ugnot at the realm's own address, an outbid bidder is refunded
// in the same transaction that outbids them, bids landing in the final
// blocks extend the auction (anti-sniping), and settlement pays the
// seller automatically minus a 2% house fee that accrues to an auditable
// till. There is no backend and no separate frontend: gnoweb renders the
// board through Render() and its Actions tab drives every function.
//
// Payment safety follows the Gno security guide, exactly as in the
// canonical atomicswap example: the only payable function (Bid) requires
// a direct user call (cur.Previous().IsUserCall()) and reads the amount
// from unsafe.OriginSend(), so the coins checked are the coins that
// actually landed at this realm's address. All payouts go through a
// BankerTypeRealmSend banker created from the live cur; a failed send
// panics and reverts the whole transaction, so state can never record a
// payment that did not happen. The keeper can only withdraw the fee
// till — escrowed bids are unreachable by anyone, keeper included,
// outside the Bid/Settle flows.
package gavel

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------------------
// Constants

const (
	denom = "ugnot"

	// feeBps is the house fee in basis points of the winning bid (2%).
	feeBps = 200

	// minStartBidUgnot is the smallest opening bid: 0.001 GNOT.
	minStartBidUgnot = 1_000

	// minIncrementFloorUgnot is the smallest allowed outbid step:
	// the larger of 1% of the current bid and this floor (0.001 GNOT).
	minIncrementFloorUgnot = 1_000

	// Duration bounds in blocks (~5s per block on Onyx):
	// 20 blocks ≈ 2 minutes, 500_000 blocks ≈ 29 days.
	minDurationBlocks = 20
	maxDurationBlocks = 500_000

	// antiSnipeWindowBlocks / antiSnipeExtensionBlocks: a bid landing
	// within the final window extends the end by the extension.
	antiSnipeWindowBlocks    = 10
	antiSnipeExtensionBlocks = 10

	// Input caps.
	maxTitleLen   = 80
	maxLoreLen    = 560
	maxNicknameLn = 24

	// maxOpenPerSeller bounds griefing by listing spam.
	maxOpenPerSeller = 10

	statusOpen      = "open"
	statusSettled   = "settled"
	statusCancelled = "cancelled"
)

// keeperAddress is the deployer's address (key "gavel-deployer" in the
// local keybase). It is fixed in code before deployment: the deploy key
// was generated first, this constant was set to its address, and the
// package is deployed into the same address's namespace. The keeper
// seeds demo auctions and withdraws the fee till; it has no power over
// escrowed bids.
const keeperAddress = address("g1t0nj59d544xvryh58dehktyu7hxfqld7g0w75v")

// ---------------------------------------------------------------------------
// State

// Auction is one treasure under the gavel.
type Auction struct {
	ID            int64
	Seller        address
	Title         string
	Lore          string
	StartBidUgnot int64
	HighestBid    int64 // ugnot; 0 while there are no bids
	HighestBidder address
	BidCount      int64
	CreatedHeight int64
	EndHeight     int64
	Status        string // statusOpen | statusSettled | statusCancelled
}

// Patron is the house's record of one gnome: Hall of Fame material.
type Patron struct {
	Nickname     string
	AuctionsWon  int64
	TotalSpent   int64 // ugnot, winning bids only
	AuctionsSold int64
	TotalEarned  int64 // ugnot, after-fee proceeds
	BidsPlaced   int64
}

// Sale is one settled auction, kept for the Hall of Fame.
type Sale struct {
	AuctionID int64
	Title     string
	Amount    int64 // ugnot, winning bid
	Winner    address
	Seller    address
}

var (
	keeper address = keeperAddress

	auctions []*Auction

	patrons     = map[address]*Patron{}
	patronOrder []address // insertion order, for deterministic output

	sales []Sale

	nextID       int64 = 1
	totalSettled int64
	totalVolume  int64 // ugnot, sum of winning bids
	till         int64 // ugnot, accumulated house fees held at the realm
)

// ---------------------------------------------------------------------------
// Helpers

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

func getAuction(id int64) *Auction {
	if id < 1 || id >= nextID {
		panic("auction not found")
	}
	return auctions[id-1]
}

func patronOf(addr address) *Patron {
	p, ok := patrons[addr]
	if !ok {
		p = &Patron{}
		patrons[addr] = p
		patronOrder = append(patronOrder, addr)
	}
	return p
}

// minNextBid returns the smallest acceptable next bid for an auction.
func minNextBid(a *Auction) int64 {
	if a.BidCount == 0 {
		return a.StartBidUgnot
	}
	inc := a.HighestBid / 100 // 1%
	if inc < minIncrementFloorUgnot {
		inc = minIncrementFloorUgnot
	}
	return a.HighestBid + inc
}

// sendUgnot pays amt ugnot out of the realm's own balance.
func sendUgnot(cur realm, to address, amt int64) {
	if amt <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amt)))
}

// sanitizeInline makes user text safe for single-line markdown output.
func sanitizeInline(s string) string {
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	s = strings.ReplaceAll(s, "|", "/")
	return strings.TrimSpace(s)
}

// sanitizeLore cleans multi-line lore: keeps line breaks, drops backticks
// and leading markdown heading markers per line.
func sanitizeLore(s string) string {
	s = strings.ReplaceAll(s, "\r", "")
	s = strings.ReplaceAll(s, "`", "'")
	lines := strings.Split(s, "\n")
	for i, ln := range lines {
		lines[i] = strings.TrimLeft(ln, "# ")
	}
	return strings.TrimSpace(strings.Join(lines, "\n"))
}

// ---------------------------------------------------------------------------
// Listing

// ListTreasure puts a new treasure under the gavel and returns a
// human-readable confirmation including the auction ID. The auction
// ends at current height + durationBlocks.
func ListTreasure(cur realm, title string, lore string, startBidUgnot int64, durationBlocks int64) string {
	seller := cur.Previous().Address()

	title = sanitizeInline(title)
	require(len(title) > 0, "title must not be empty")
	require(len(title) <= maxTitleLen, "title too long (max 80 chars)")
	lore = sanitizeLore(lore)
	require(len(lore) <= maxLoreLen, "lore too long (max 560 chars)")
	require(startBidUgnot >= minStartBidUgnot, "starting bid below minimum (1000 ugnot)")
	require(durationBlocks >= minDurationBlocks, "duration too short (min 20 blocks)")
	require(durationBlocks <= maxDurationBlocks, "duration too long (max 500000 blocks)")

	open := 0
	for _, a := range auctions {
		if a.Seller == seller && a.Status == statusOpen {
			open++
		}
	}
	require(open < maxOpenPerSeller, "too many open auctions for this seller (max 10)")

	h := runtime.ChainHeight()
	a := &Auction{
		ID:            nextID,
		Seller:        seller,
		Title:         title,
		Lore:          lore,
		StartBidUgnot: startBidUgnot,
		CreatedHeight: h,
		EndHeight:     h + durationBlocks,
		Status:        statusOpen,
	}
	auctions = append(auctions, a)
	nextID++
	patronOf(seller)

	chain.Emit("AuctionListed",
		"id", strconv.FormatInt(a.ID, 10),
		"seller", seller.String(),
		"start_bid_ugnot", strconv.FormatInt(a.StartBidUgnot, 10),
		"end_height", strconv.FormatInt(a.EndHeight, 10),
	)
	return "auction #" + strconv.FormatInt(a.ID, 10) + " listed: \"" + a.Title +
		"\" opens at " + formatGNOT(a.StartBidUgnot) +
		", ends at block " + strconv.FormatInt(a.EndHeight, 10)
}

// ---------------------------------------------------------------------------
// Bidding

// Bid places a bid on an open auction. The bid amount is the ugnot
// attached to the call (-send); the full amount counts as the bid.
// The previous highest bidder, if any, is refunded in full inside the
// same transaction. A bid landing within the final anti-sniping window
// extends the auction.
func Bid(cur realm, id int64) string {
	// Payment safety: only a direct EOA call makes OriginSend describe
	// a real receipt at this realm.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted for bids")
	}
	bidder := cur.Previous().Address()

	a := getAuction(id)
	require(a.Status == statusOpen, "auction is not open")
	h := runtime.ChainHeight()
	require(h < a.EndHeight, "auction has ended; settle it instead")
	require(bidder != a.Seller, "seller cannot bid on their own auction")

	sent := unsafe.OriginSend()
	amount := sent.AmountOf(denom)
	require(amount > 0, "attach a bid in ugnot with -send")
	require(amount >= minNextBid(a), "bid below minimum next bid of "+formatGNOT(minNextBid(a)))

	// Refund the outbid bidder first; a failed send reverts everything.
	prevBidder, prevBid := a.HighestBidder, a.HighestBid
	if a.BidCount > 0 {
		sendUgnot(cur, prevBidder, prevBid)
	}

	a.HighestBid = amount
	a.HighestBidder = bidder
	a.BidCount++
	patronOf(bidder).BidsPlaced++

	extended := false
	if a.EndHeight-h <= antiSnipeWindowBlocks {
		a.EndHeight += antiSnipeExtensionBlocks
		extended = true
	}

	chain.Emit("BidPlaced",
		"id", strconv.FormatInt(a.ID, 10),
		"bidder", bidder.String(),
		"amount_ugnot", strconv.FormatInt(amount, 10),
		"bids", strconv.FormatInt(a.BidCount, 10),
		"end_height", strconv.FormatInt(a.EndHeight, 10),
	)
	msg := "bid placed on auction #" + strconv.FormatInt(a.ID, 10) +
		": " + formatGNOT(amount) + " (bid #" + strconv.FormatInt(a.BidCount, 10) + ")"
	if extended {
		msg += " — anti-sniping: end extended to block " + strconv.FormatInt(a.EndHeight, 10)
	}
	return msg
}

// ---------------------------------------------------------------------------
// Settlement & cancellation

// Settle closes an auction whose end height has passed. Anyone may
// call it. With a winner, the seller receives the winning bid minus
// the 2% house fee and the fee accrues to the till. With no bids the
// auction simply closes.
func Settle(cur realm, id int64) string {
	a := getAuction(id)
	require(a.Status == statusOpen, "auction is not open")
	h := runtime.ChainHeight()
	require(h >= a.EndHeight, "auction has not ended yet")

	a.Status = statusSettled
	totalSettled++

	if a.BidCount == 0 {
		chain.Emit("AuctionSettled",
			"id", strconv.FormatInt(a.ID, 10),
			"amount_ugnot", "0",
		)
		return "auction #" + strconv.FormatInt(a.ID, 10) + " settled with no bids"
	}

	fee := a.HighestBid * feeBps / 10_000
	proceeds := a.HighestBid - fee
	till += fee
	totalVolume += a.HighestBid

	sendUgnot(cur, a.Seller, proceeds)

	w := patronOf(a.HighestBidder)
	w.AuctionsWon++
	w.TotalSpent += a.HighestBid
	s := patronOf(a.Seller)
	s.AuctionsSold++
	s.TotalEarned += proceeds

	sales = append(sales, Sale{
		AuctionID: a.ID,
		Title:     a.Title,
		Amount:    a.HighestBid,
		Winner:    a.HighestBidder,
		Seller:    a.Seller,
	})

	chain.Emit("AuctionSettled",
		"id", strconv.FormatInt(a.ID, 10),
		"winner", a.HighestBidder.String(),
		"seller", a.Seller.String(),
		"amount_ugnot", strconv.FormatInt(a.HighestBid, 10),
		"fee_ugnot", strconv.FormatInt(fee, 10),
	)
	return "auction #" + strconv.FormatInt(a.ID, 10) + " settled: " +
		formatGNOT(a.HighestBid) + " from " + displayName(a.HighestBidder) +
		"; seller received " + formatGNOT(proceeds) +
		" (house fee " + formatGNOT(fee) + ")"
}

// Cancel takes an open auction with no bids off the board. Seller only.
func Cancel(cur realm, id int64) string {
	caller := cur.Previous().Address()
	a := getAuction(id)
	require(a.Status == statusOpen, "auction is not open")
	require(caller == a.Seller, "only the seller can cancel")
	require(a.BidCount == 0, "cannot cancel an auction with bids")
	a.Status = statusCancelled
	chain.Emit("AuctionCancelled", "id", strconv.FormatInt(a.ID, 10))
	return "auction #" + strconv.FormatInt(a.ID, 10) + " cancelled"
}

// ---------------------------------------------------------------------------
// Patrons & keeper

// SetNickname sets the caller's Hall of Fame display name.
func SetNickname(cur realm, name string) string {
	caller := cur.Previous().Address()
	name = sanitizeInline(name)
	require(len(name) > 0, "nickname must not be empty")
	require(len(name) <= maxNicknameLn, "nickname too long (max 24 chars)")
	patronOf(caller).Nickname = name
	return "nickname set to \"" + name + "\""
}

// WithdrawTill sends the accumulated house fees to the keeper and
// zeroes the till counter. Keeper only. Escrowed bids are never part
// of the till and cannot be withdrawn here.
func WithdrawTill(cur realm) string {
	caller := cur.Previous().Address()
	require(caller == keeper, "only the keeper can withdraw the till")
	require(till > 0, "the till is empty")
	amt := till
	till = 0
	sendUgnot(cur, keeper, amt)
	return "till withdrawn: " + formatGNOT(amt)
}

// ---------------------------------------------------------------------------
// Getters (read-only; used by tests, tools and other realms)

// GetAuction returns one auction's fields.
func GetAuction(id int64) (seller address, title string, lore string, startBidUgnot int64, highestBidUgnot int64, highestBidder address, bidCount int64, endHeight int64, status string, found bool) {
	if id < 1 || id >= nextID {
		return "", "", "", 0, 0, "", 0, 0, "", false
	}
	a := auctions[id-1]
	return a.Seller, a.Title, a.Lore, a.StartBidUgnot, a.HighestBid, a.HighestBidder, a.BidCount, a.EndHeight, a.Status, true
}

// GetStats returns the house's headline numbers.
func GetStats() (listed int64, settled int64, volumeUgnot int64, tillUgnot int64, patronCount int64) {
	return nextID - 1, totalSettled, totalVolume, till, int64(len(patronOrder))
}

// GetPatron returns one patron's Hall of Fame record.
func GetPatron(addr address) (nickname string, won int64, spentUgnot int64, sold int64, earnedUgnot int64, bids int64, found bool) {
	p, ok := patrons[addr]
	if !ok {
		return "", 0, 0, 0, 0, 0, false
	}
	return p.Nickname, p.AuctionsWon, p.TotalSpent, p.AuctionsSold, p.TotalEarned, p.BidsPlaced, true
}

// MinNextBid exposes the smallest acceptable next bid for an auction.
func MinNextBid(id int64) int64 {
	if id < 1 || id >= nextID {
		return 0
	}
	return minNextBid(auctions[id-1])
}

// displayName renders a patron as nickname (short address) or a short
// address when they never set a nickname.
func displayName(addr address) string {
	if p, ok := patrons[addr]; ok && p.Nickname != "" {
		return p.Nickname + " (" + shortAddr(addr) + ")"
	}
	return shortAddr(addr)
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 13 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// formatGNOT renders ugnot as a trimmed GNOT decimal: 1500000 → "1.5 GNOT".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac, 10)
	for len(fs) < 6 {
		fs = "0" + fs
	}
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}
