// Package auction runs timed English auctions in native GNOT. Anyone can bid at least 5% more than
// the highest bid; the previous highest bidder is refunded straight away. A bid in the last two
// minutes extends the auction by two minutes. After the deadline anyone can settle it, which pays
// the seller the winning bid.
package auction

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const (
	denom           = "ugnot"
	ugnotPerGnot    = 1000000
	maxTitleLen     = 80
	maxDescLen      = 500
	minDurationSecs = 60
	maxDurationSecs = 30 * 24 * 3600
	extendWindow    = 120 // a bid in the last 120 seconds...
	extendBy        = 120 // ...pushes the deadline out by 120 seconds
	listLimit       = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle       = "title must be 1-80 printable characters"
	errDescription = "description must be at most 500 printable characters"
	errStartingBid = "starting bid must be greater than zero"
	errDuration    = "duration must be between 60 seconds and 30 days"
	errUnknown     = "unknown auction"
	errNotUserCall = "only direct user calls (maketx call) are accepted"
	errPayment     = "send exactly one coin denomination: ugnot, amount greater than zero"
	errEnded       = "this auction has ended"
	errSeller      = "the seller cannot bid on their own auction"
	errTooLow      = "bid is below the minimum next bid"
	errNotSeller   = "only the seller can do this"
	errStillOpen   = "the auction is still running"
	errSettled     = "this auction has already been settled"
	errHasBids     = "an auction with bids cannot be cancelled"
)

// Auction is one item for sale.
type Auction struct {
	id          int
	seller      address
	title       string
	description string
	startingBid int64 // ugnot
	highBid     int64 // ugnot, 0 until the first bid
	highBidder  address
	bids        int
	deadline    int64  // unix seconds, block time
	settled     string // "", "sold", "unsold" or "cancelled"
}

// auctions[i] has id i+1.
var auctions []*Auction

// Create opens an auction owned by the caller. startingBid is in ugnot.
func Create(cur realm, title, description string, startingBid, durationSecs int64) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(description) > maxDescLen || !cleanText(description) {
		panic(errDescription)
	}
	if startingBid <= 0 {
		panic(errStartingBid)
	}
	if durationSecs < minDurationSecs || durationSecs > maxDurationSecs {
		panic(errDuration)
	}
	id := len(auctions) + 1
	auctions = append(auctions, &Auction{
		id:          id,
		seller:      cur.Previous().Address(),
		title:       title,
		description: description,
		startingBid: startingBid,
		deadline:    time.Now().Unix() + durationSecs,
	})
	return id
}

// Bid places the ugnot attached to this call as a bid on auction id. It must be at least the minimum
// next bid. The previous highest bidder is refunded in full.
func Bid(cur realm, id int) {
	// These two checks must stay together: OriginSend() describes the coins attached to the
	// transaction, which reach this realm only when the caller is a plain user account.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic(errPayment)
	}
	amount := sent.AmountOf(denom)

	a := mustGet(id)
	now := time.Now().Unix()
	if a.state(now) != "open" {
		panic(errEnded)
	}
	who := cur.Previous().Address()
	if who == a.seller {
		panic(errSeller)
	}
	if amount < a.minNextBid() {
		panic(errTooLow)
	}

	// Effects first, then pay the previous leader back.
	previous := a.highBidder
	previousBid := a.highBid
	a.highBidder = who
	a.highBid = amount
	a.bids++
	if a.deadline-now <= extendWindow {
		a.deadline = now + extendBy
	}
	if previousBid > 0 {
		pay(cur, previous, previousBid)
	}
}

// Settle ends the auction after its deadline. With bids, the seller is paid the winning bid.
// Anyone can call it.
func Settle(cur realm, id int) {
	a := mustGet(id)
	if a.settled != "" {
		panic(errSettled)
	}
	if time.Now().Unix() < a.deadline {
		panic(errStillOpen)
	}
	if a.bids == 0 {
		a.settled = "unsold"
		return
	}
	a.settled = "sold" // effects before the transfer
	pay(cur, a.seller, a.highBid)
}

// Cancel closes an auction that has no bids. Only the seller can do this.
func Cancel(cur realm, id int) {
	a := mustGet(id)
	if cur.Previous().Address() != a.seller {
		panic(errNotSeller)
	}
	if a.settled != "" {
		panic(errSettled)
	}
	if a.bids > 0 {
		panic(errHasBids)
	}
	a.settled = "cancelled"
}

// AuctionCount returns how many auctions exist.
func AuctionCount() int {
	return len(auctions)
}

// AuctionJSON returns auction id as a JSON object string (read-only).
func AuctionJSON(id int) string {
	return mustGet(id).json(time.Now().Unix())
}

// ListJSON returns the newest auctions (at most 20) as a JSON array string.
func ListJSON() string {
	now := time.Now().Unix()
	out := "["
	shown := 0
	for i := len(auctions) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += auctions[i].json(now)
		shown++
	}
	return out + "]"
}

// Render shows the auction list at the root path and one auction at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(auctions) {
		return "# Auction not found\n\nUse a numeric auction id, for example `:1`.\n"
	}
	return renderAuction(auctions[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Auction {
	if id < 1 || id > len(auctions) {
		panic(errUnknown)
	}
	return auctions[id-1]
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// minNextBid is the starting bid, then 5% above the highest bid (at least 1 ugnot more).
func (a *Auction) minNextBid() int64 {
	if a.bids == 0 {
		return a.startingBid
	}
	step := a.highBid / 20
	if step < 1 {
		step = 1
	}
	return a.highBid + step
}

// state is "open", "ended" (deadline passed, not settled yet), "sold", "unsold" or "cancelled".
func (a *Auction) state(now int64) string {
	if a.settled != "" {
		return a.settled
	}
	if now < a.deadline {
		return "open"
	}
	return "ended"
}

func (a *Auction) json(now int64) string {
	remaining := int64(0)
	if now < a.deadline {
		remaining = a.deadline - now
	}
	leader := ""
	if a.bids > 0 {
		leader = a.highBidder.String()
	}
	return "{" +
		`"id":` + strconv.Itoa(a.id) + "," +
		`"seller":` + jsonString(a.seller.String()) + "," +
		`"title":` + jsonString(a.title) + "," +
		`"description":` + jsonString(a.description) + "," +
		`"startingBid":` + strconv.FormatInt(a.startingBid, 10) + "," +
		`"highBid":` + strconv.FormatInt(a.highBid, 10) + "," +
		`"highBidder":` + jsonString(leader) + "," +
		`"minNextBid":` + strconv.FormatInt(a.minNextBid(), 10) + "," +
		`"bids":` + strconv.Itoa(a.bids) + "," +
		`"deadline":` + strconv.FormatInt(a.deadline, 10) + "," +
		`"secondsRemaining":` + strconv.FormatInt(remaining, 10) + "," +
		`"status":` + jsonString(a.state(now)) +
		"}"
}

func renderList() string {
	out := "# Auctions\n\n"
	if len(auctions) == 0 {
		return out + "No auctions yet.\n"
	}
	now := time.Now().Unix()
	shown := 0
	for i := len(auctions) - 1; i >= 0 && shown < listLimit; i-- {
		a := auctions[i]
		price := "starts at " + formatGnot(a.startingBid)
		if a.bids > 0 {
			price = "high bid " + formatGnot(a.highBid)
		}
		out += "- **#" + strconv.Itoa(a.id) + "** " + escape(a.title) + " - " + price + " GNOT, " + a.state(now) + "\n"
		shown++
	}
	return out
}

func renderAuction(a *Auction) string {
	now := time.Now().Unix()
	out := "# " + escape(a.title) + "\n\n"
	if a.description != "" {
		out += escape(a.description) + "\n\n"
	}
	out += "- **Status:** " + a.state(now) + "\n"
	out += "- Starting bid: " + formatGnot(a.startingBid) + " GNOT\n"
	if a.bids > 0 {
		out += "- **High bid:** " + formatGnot(a.highBid) + " GNOT by " + a.highBidder.String() + " (" + strconv.Itoa(a.bids) + " bid(s))\n"
	} else {
		out += "- No bids yet\n"
	}
	if a.state(now) == "open" {
		out += "- Minimum next bid: " + formatGnot(a.minNextBid()) + " GNOT\n"
		out += "- Time left: " + strconv.FormatInt(a.deadline-now, 10) + " seconds\n"
	}
	out += "- Seller: " + a.seller.String() + "\n"
	return out
}

// formatGnot renders an ugnot amount as GNOT with up to 6 decimals.
func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	out := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return out
	}
	digits := strconv.FormatInt(frac, 10)
	digits = strings.Repeat("0", 6-len(digits)) + digits
	return out + "." + strings.TrimRight(digits, "0")
}

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
