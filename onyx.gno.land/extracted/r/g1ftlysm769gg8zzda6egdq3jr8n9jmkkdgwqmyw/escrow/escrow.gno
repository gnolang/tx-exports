// Package escrow holds a buyer's payment until the deal is done. A seller lists an item with a price.
// A buyer pays that exact price into escrow. The seller ships; the buyer confirms and the seller is paid.
// If the seller never ships, the buyer can reclaim the payment after a waiting period. If the buyer never
// confirms, the seller can claim it after the same period, unless the buyer opened a dispute. A disputed
// deal is settled by the two sides: the buyer confirms, or the seller refunds. There is no third-party arbiter.
package escrow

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
	maxNoteLen      = 200
	minWindowSecs   = 60
	maxWindowSecs   = 30 * 24 * 3600
	listLimit       = 20
	statusListed    = "listed"
	statusPaid      = "paid"
	statusShipped   = "shipped"
	statusDisputed  = "disputed"
	statusCompleted = "completed"
	statusRefunded  = "refunded"
	statusCancelled = "cancelled"
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle       = "title must be 1-80 printable characters"
	errDescription = "description must be at most 500 printable characters"
	errPrice       = "price must be greater than zero"
	errWindow      = "waiting period must be between 60 seconds and 30 days"
	errUnknown     = "unknown listing"
	errNotUserCall = "only direct user calls (maketx call) are accepted"
	errWrongAmount = "send exactly the listed price in ugnot, and nothing else"
	errState       = "this listing is not in the right state for that"
	errSeller      = "the seller cannot buy their own listing"
	errNotSeller   = "only the seller can do this"
	errNotBuyer    = "only the buyer can do this"
	errNote        = "note must be 1-200 printable characters"
	errTooEarly    = "the waiting period has not ended yet"
)

// Listing is one item and, once bought, its escrowed payment.
type Listing struct {
	id          int
	seller      address
	buyer       address
	title       string
	description string
	price       int64 // ugnot
	windowSecs  int64
	status      string
	paidAt      int64
	shippedAt   int64
	note        string // shipping note from the seller
	reason      string // dispute reason from the buyer
}

// listings[i] has id i+1.
var listings []*Listing

// CreateListing offers an item for price ugnot. windowSecs is how long each side has to act
// before the other can step in (shipping, then confirming).
func CreateListing(cur realm, title, description string, price, windowSecs int64) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title) {
		panic(errTitle)
	}
	if len(description) > maxDescLen || !cleanText(description) {
		panic(errDescription)
	}
	if price <= 0 {
		panic(errPrice)
	}
	if windowSecs < minWindowSecs || windowSecs > maxWindowSecs {
		panic(errWindow)
	}
	id := len(listings) + 1
	listings = append(listings, &Listing{
		id:          id,
		seller:      cur.Previous().Address(),
		title:       title,
		description: description,
		price:       price,
		windowSecs:  windowSecs,
		status:      statusListed,
	})
	return id
}

// Buy pays exactly the listed price into escrow.
func Buy(cur realm, id int) {
	// These two checks must stay together: OriginSend() describes the coins attached to the
	// transaction, which reach this realm only when the caller is a plain user account.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	l := mustGet(id)
	if l.status != statusListed {
		panic(errState)
	}
	who := cur.Previous().Address()
	if who == l.seller {
		panic(errSeller)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) != l.price {
		panic(errWrongAmount)
	}
	l.buyer = who
	l.status = statusPaid
	l.paidAt = time.Now().Unix()
}

// Ship tells the buyer the item is on its way. Only the seller, after the buyer has paid.
func Ship(cur realm, id int, note string) {
	l := mustGet(id)
	if cur.Previous().Address() != l.seller {
		panic(errNotSeller)
	}
	if l.status != statusPaid {
		panic(errState)
	}
	note = strings.TrimSpace(note)
	if note == "" || len(note) > maxNoteLen || !cleanText(note) {
		panic(errNote)
	}
	l.note = note
	l.status = statusShipped
	l.shippedAt = time.Now().Unix()
}

// Confirm releases the payment to the seller. Only the buyer, once the item has shipped
// (also while a dispute is open).
func Confirm(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.buyer {
		panic(errNotBuyer)
	}
	if l.status != statusShipped && l.status != statusDisputed {
		panic(errState)
	}
	l.status = statusCompleted // effects before the transfer
	pay(cur, l.seller, l.price)
}

// Dispute freezes the seller's right to claim the payment by waiting. Only the buyer, after shipping.
// The deal then ends when the buyer confirms or the seller refunds.
func Dispute(cur realm, id int, reason string) {
	l := mustGet(id)
	if cur.Previous().Address() != l.buyer {
		panic(errNotBuyer)
	}
	if l.status != statusShipped {
		panic(errState)
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > maxNoteLen || !cleanText(reason) {
		panic(errNote)
	}
	l.reason = reason
	l.status = statusDisputed
}

// Refund returns the payment to the buyer. Only the seller, any time after the buyer has paid.
func Refund(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.seller {
		panic(errNotSeller)
	}
	if l.status != statusPaid && l.status != statusShipped && l.status != statusDisputed {
		panic(errState)
	}
	l.status = statusRefunded // effects before the transfer
	pay(cur, l.buyer, l.price)
}

// Reclaim returns the payment to the buyer when the seller has not shipped within the waiting period.
func Reclaim(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.buyer {
		panic(errNotBuyer)
	}
	if l.status != statusPaid {
		panic(errState)
	}
	if time.Now().Unix() < l.paidAt+l.windowSecs {
		panic(errTooEarly)
	}
	l.status = statusRefunded // effects before the transfer
	pay(cur, l.buyer, l.price)
}

// Claim pays the seller when the buyer has not confirmed within the waiting period after shipping.
// It does not work while a dispute is open.
func Claim(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.seller {
		panic(errNotSeller)
	}
	if l.status != statusShipped {
		panic(errState)
	}
	if time.Now().Unix() < l.shippedAt+l.windowSecs {
		panic(errTooEarly)
	}
	l.status = statusCompleted // effects before the transfer
	pay(cur, l.seller, l.price)
}

// Cancel takes a listing down before anyone has bought it. Only the seller.
func Cancel(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.seller {
		panic(errNotSeller)
	}
	if l.status != statusListed {
		panic(errState)
	}
	l.status = statusCancelled
}

// ListingCount returns how many listings exist.
func ListingCount() int {
	return len(listings)
}

// ListingJSON returns listing id as a JSON object string (read-only).
func ListingJSON(id int) string {
	return mustGet(id).json(time.Now().Unix())
}

// ListJSON returns the newest listings (at most 20) as a JSON array string.
func ListJSON() string {
	now := time.Now().Unix()
	out := "["
	shown := 0
	for i := len(listings) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += listings[i].json(now)
		shown++
	}
	return out + "]"
}

// Render shows the listings at the root path and one listing at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(listings) {
		return "# Listing not found\n\nUse a numeric listing id, for example `:1`.\n"
	}
	return renderListing(listings[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Listing {
	if id < 1 || id > len(listings) {
		panic(errUnknown)
	}
	return listings[id-1]
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// actAt is when the next waiting period ends, or 0 when no period is running.
func (l *Listing) actAt() int64 {
	switch l.status {
	case statusPaid:
		return l.paidAt + l.windowSecs
	case statusShipped:
		return l.shippedAt + l.windowSecs
	}
	return 0
}

func (l *Listing) json(now int64) string {
	remaining := int64(0)
	if at := l.actAt(); at > now {
		remaining = at - now
	}
	return "{" +
		`"id":` + strconv.Itoa(l.id) + "," +
		`"seller":` + jsonString(l.seller.String()) + "," +
		`"buyer":` + jsonString(l.buyer.String()) + "," +
		`"title":` + jsonString(l.title) + "," +
		`"description":` + jsonString(l.description) + "," +
		`"price":` + strconv.FormatInt(l.price, 10) + "," +
		`"status":` + jsonString(l.status) + "," +
		`"windowSecs":` + strconv.FormatInt(l.windowSecs, 10) + "," +
		`"secondsRemaining":` + strconv.FormatInt(remaining, 10) + "," +
		`"note":` + jsonString(l.note) + "," +
		`"reason":` + jsonString(l.reason) +
		"}"
}

func renderList() string {
	out := "# Escrow listings\n\n"
	if len(listings) == 0 {
		return out + "No listings yet.\n"
	}
	shown := 0
	for i := len(listings) - 1; i >= 0 && shown < listLimit; i-- {
		l := listings[i]
		out += "- **#" + strconv.Itoa(l.id) + "** " + escape(l.title) + " - " + formatGnot(l.price) + " GNOT, " + l.status + "\n"
		shown++
	}
	return out
}

func renderListing(l *Listing) string {
	now := time.Now().Unix()
	out := "# " + escape(l.title) + "\n\n"
	if l.description != "" {
		out += escape(l.description) + "\n\n"
	}
	out += "- **Price:** " + formatGnot(l.price) + " GNOT\n"
	out += "- **Status:** " + l.status + "\n"
	out += "- Seller: " + l.seller.String() + "\n"
	if l.buyer.String() != "" {
		out += "- Buyer: " + l.buyer.String() + "\n"
	}
	if l.note != "" {
		out += "- Shipping note: " + escape(l.note) + "\n"
	}
	if l.reason != "" {
		out += "- Dispute: " + escape(l.reason) + "\n"
	}
	if at := l.actAt(); at > now {
		out += "- Waiting period ends in " + strconv.FormatInt(at-now, 10) + " seconds\n"
	}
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
