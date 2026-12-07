// Package haggle is an on-chain haggling market.
//
// A seller lists an item with a secret-ish floor price. A buyer locks
// their ceiling price in escrow. Two simple agents (one per side) then
// trade offers round by round, never going past the limits their humans
// set. If they meet, the seller is paid and the buyer gets the change.
// If not, the buyer gets everything back. Every round is logged, and the
// log is fingerprinted with sha256 so anyone can check it later.
package haggle

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

const (
	denom     = "ugnot"
	maxRounds = 10
	maxAmount = 1_000_000_000_000_000 // 1 billion GNOT; keeps round math far from int64 overflow
	maxTalks  = 100                   // negotiations per listing; bounds storage
	maxTries  = 3                     // negotiations per buyer per listing; limits floor probing
	pageSize  = 20                    // listings shown on the market page
	showTalks = 5                     // newest negotiations shown on a listing page
)

// Each agent has a personality: how fast it gives ground.
const (
	Steady   = "steady"   // one step every round
	Stubborn = "stubborn" // holds firm for two rounds, then gives two steps a round
	Eager    = "eager"    // two steps every round
)

type Status string

const (
	Open      Status = "open"
	Sold      Status = "sold"
	Cancelled Status = "cancelled"
)

type Listing struct {
	ID         int
	Item       string
	Seller     address
	Floor      int64 // lowest price the seller accepts
	OpeningAsk int64 // seller agent's first ask
	AskStep    int64 // how much the seller agent drops each round
	Style      string
	Status     Status
	Talks      []*Talk
}

type Talk struct {
	Buyer      address
	Ceiling    int64 // highest price the buyer pays (locked in escrow)
	OpeningBid int64
	BidStep    int64
	Style      string
	Rounds     []string
	Deal       bool
	Price      int64
	LogHash    string
	Height     int64
}

var (
	listings []*Listing
	// running totals so Render never has to loop over everything
	openCount   int
	dealCount   int
	tradeVolume int64
	// the Tavern Board: best bargain and quickest handshake so far
	bestCut    int64 // percent below the opening ask
	bestCutID  int
	fastRounds int
	fastID     int
)

// ListItem puts an item up for haggling. Prices are in ugnot
// (1 GNOT = 1,000,000 ugnot). style picks the seller agent's
// personality: "steady", "stubborn" or "eager". Returns the listing ID.
func ListItem(cur realm, item string, floor, openingAsk, askStep int64, style string) int {
	item = strings.TrimSpace(item)
	if item == "" || len(item) > 80 {
		panic("item name must be 1-80 characters")
	}
	if !safeName(item) {
		panic("item name may only use letters, numbers, spaces and - . , ' ! ? ( ) & / +")
	}
	if floor <= 0 || askStep <= 0 {
		panic("floor and askStep must be positive")
	}
	if floor > maxAmount || openingAsk > maxAmount || askStep > maxAmount {
		panic("amounts too large")
	}
	if openingAsk < floor {
		panic("openingAsk must be at least the floor")
	}
	mustStyle(style)
	l := &Listing{
		ID:         len(listings) + 1,
		Item:       item,
		Seller:     cur.Previous().Address(),
		Floor:      floor,
		OpeningAsk: openingAsk,
		AskStep:    askStep,
		Style:      style,
		Status:     Open,
	}
	listings = append(listings, l)
	openCount++
	chain.Emit("Listed", "id", strconv.Itoa(l.ID), "item", item)
	return l.ID
}

// Haggle sends your buyer agent to negotiate for a listing.
// Send your ceiling price with the call (-send "<ceiling>ugnot").
// style picks your agent's personality: "steady", "stubborn" or "eager".
// The agents negotiate right away; you get your change or a full refund.
func Haggle(cur realm, id int, openingBid, bidStep int64, style string) string {
	if !cur.Previous().IsUserCall() {
		panic("call this directly with gnokey maketx call")
	}
	l := mustGet(id)
	if l.Status != Open {
		panic("listing is not open")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("you can't haggle with yourself")
	}
	if len(l.Talks) >= maxTalks {
		panic("this listing has had too many negotiations")
	}
	tries := 0
	for _, old := range l.Talks {
		if old.Buyer == buyer {
			tries++
		}
	}
	if tries >= maxTries {
		panic("you've already haggled " + strconv.Itoa(maxTries) + " times for this listing")
	}
	sent := unsafe.OriginSend()
	ceiling := sent.AmountOf(denom)
	if ceiling <= 0 || len(sent) != 1 {
		panic("send your ceiling price in ugnot only, with -send")
	}
	if openingBid <= 0 || bidStep <= 0 || openingBid > ceiling {
		panic("openingBid and bidStep must be positive, openingBid <= ceiling")
	}
	if ceiling > maxAmount || bidStep > maxAmount {
		panic("amounts too large")
	}
	mustStyle(style)

	t := &Talk{
		Buyer:      buyer,
		Ceiling:    ceiling,
		OpeningBid: openingBid,
		BidStep:    bidStep,
		Style:      style,
		Height:     runtime.ChainHeight(),
	}
	negotiate(l, t)
	l.Talks = append(l.Talks, t)

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	me := cur.Address()
	if t.Deal {
		l.Status = Sold
		openCount--
		dealCount++
		tradeVolume += t.Price
		if cut := (l.OpeningAsk - t.Price) * 100 / l.OpeningAsk; bestCutID == 0 || cut > bestCut {
			bestCut, bestCutID = cut, id
		}
		if n := len(t.Rounds); fastID == 0 || n < fastRounds {
			fastRounds, fastID = n, id
		}
		bnk.SendCoins(me, l.Seller, coins(t.Price))
		if change := ceiling - t.Price; change > 0 {
			bnk.SendCoins(me, buyer, coins(change))
		}
		chain.Emit("Deal", "id", strconv.Itoa(id), "buyer", buyer.String(), "price", fmtInt(t.Price), "hash", t.LogHash)
		return "deal at " + fmtInt(t.Price) + " ugnot, log hash " + t.LogHash
	}
	bnk.SendCoins(me, buyer, coins(ceiling))
	chain.Emit("NoDeal", "id", strconv.Itoa(id), "buyer", buyer.String(), "hash", t.LogHash)
	return "no deal, full refund, log hash " + t.LogHash
}

// Cancel lets the seller take an open listing down.
func Cancel(cur realm, id int) {
	l := mustGet(id)
	if cur.Previous().Address() != l.Seller {
		panic("only the seller can cancel")
	}
	if l.Status != Open {
		panic("listing is not open")
	}
	l.Status = Cancelled
	openCount--
	chain.Emit("Cancelled", "id", strconv.Itoa(id))
}

// negotiate runs the two agents. Each round the seller agent asks and
// the buyer agent bids, each conceding one step but never past its
// human's limit. They settle at the midpoint once the bid meets the ask.
func negotiate(l *Listing, t *Talk) {
	for r := 0; r < maxRounds; r++ {
		ask := l.OpeningAsk - moves(l.Style, r)*l.AskStep
		if ask < l.Floor {
			ask = l.Floor
		}
		bid := t.OpeningBid + moves(t.Style, r)*t.BidStep
		if bid > t.Ceiling {
			bid = t.Ceiling
		}
		line := "round " + strconv.Itoa(r+1) + ": ask " + fmtInt(ask) + ", bid " + fmtInt(bid)
		if bid >= ask {
			t.Deal = true
			t.Price = (ask + bid) / 2
			line += " -> deal at " + fmtInt(t.Price)
			t.Rounds = append(t.Rounds, line)
			break
		}
		t.Rounds = append(t.Rounds, line)
	}
	if !t.Deal {
		t.Rounds = append(t.Rounds, "no deal after "+strconv.Itoa(maxRounds)+" rounds")
	}
	t.LogHash = hashLog(l.ID, t)
}

// moves says how many steps an agent has given up by round r (0-based).
func moves(style string, r int) int64 {
	switch style {
	case Eager:
		return int64(2 * r)
	case Stubborn:
		if r < 2 {
			return 0
		}
		return int64(2 * (r - 2))
	}
	return int64(r)
}

func mustStyle(s string) {
	if s != Steady && s != Stubborn && s != Eager {
		panic("style must be steady, stubborn or eager")
	}
}

// persona gives each personality a tavern character.
func persona(s string) string {
	switch s {
	case Stubborn:
		return "Grum the Stubborn (holds firm, then caves fast)"
	case Eager:
		return "Pip the Eager (gives ground quickly)"
	}
	return "Sam the Steady (one step at a time)"
}

func hashLog(id int, t *Talk) string {
	data := "listing " + strconv.Itoa(id) + "|buyer " + t.Buyer.String() + "|" + strings.Join(t.Rounds, "|")
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
}

// VerifyLog recomputes the hash of a negotiation so anyone can check it.
func VerifyLog(id, talk int) bool {
	l := mustGet(id)
	if talk < 1 || talk > len(l.Talks) {
		panic("no such negotiation")
	}
	t := l.Talks[talk-1]
	return hashLog(id, t) == t.LogHash
}

// safeName keeps item names plain so they can't break the markdown page.
func safeName(s string) bool {
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == ' ' || r == '-' || r == '.' || r == ',' || r == '\'' || r == '!' || r == '?' ||
			r == '(' || r == ')' || r == '&' || r == '/' || r == '+':
		default:
			return false
		}
	}
	return true
}

func mustGet(id int) *Listing {
	if id < 1 || id > len(listings) {
		panic("no listing with that ID")
	}
	return listings[id-1]
}

func coins(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(denom, n)) }

func fmtInt(n int64) string { return strconv.FormatInt(n, 10) }

// Render shows the market in gnoweb. Path "" lists everything,
// a number like "1" shows one listing with its negotiation logs.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(listings) {
		return "# Not found\n\nNo listing with that ID. [Back to the market](:)\n"
	}
	return renderListing(listings[id-1])
}

func renderHome() string {
	out := "# Haggle\n\n*Agents haggle, the chain keeps score.*\n\n"
	out += "A seller sets a floor price. A buyer locks a ceiling in escrow. " +
		"Two agents trade offers round by round, never past their human's limit. " +
		"If they meet, the seller is paid and the buyer gets the change. If not, the buyer gets every ugnot back. " +
		"Each negotiation is logged and fingerprinted with sha256.\n\n"
	if len(listings) == 0 {
		return out + "No listings yet. Be the first: call `ListItem`.\n"
	}
	out += "**" + strconv.Itoa(len(listings)) + "** listings, **" + strconv.Itoa(openCount) + "** open, **" +
		strconv.Itoa(dealCount) + "** deals, **" + fmtInt(tradeVolume) + "** ugnot traded\n\n"
	if dealCount > 0 {
		out += "## Tavern Board\n\n- Best bargain: [listing " + strconv.Itoa(bestCutID) + "](:" + strconv.Itoa(bestCutID) + "), " +
			fmtInt(bestCut) + "% below the opening ask\n- Quickest handshake: [listing " + strconv.Itoa(fastID) + "](:" +
			strconv.Itoa(fastID) + "), " + strconv.Itoa(fastRounds) + " rounds\n\n"
	}
	out += "| ID | Item | Status | Opening ask | Talks |\n|---|---|---|---|---|\n"
	last := len(listings) - pageSize
	if last < 0 {
		last = 0
	}
	for i := len(listings) - 1; i >= last; i-- {
		l := listings[i]
		out += "| [" + strconv.Itoa(l.ID) + "](:" + strconv.Itoa(l.ID) + ") | " + l.Item + " | " + statusLabel(l.Status) +
			" | " + fmtInt(l.OpeningAsk) + " | " + strconv.Itoa(len(l.Talks)) + " |\n"
	}
	if last > 0 {
		out += "\nShowing the newest " + strconv.Itoa(pageSize) + ". Open any listing by its ID, like `:1`.\n"
	}
	return out
}

func renderListing(l *Listing) string {
	sid := strconv.Itoa(l.ID)
	out := "# " + l.Item + "\n\n[Back to the market](:)\n\n"
	out += "- Listing: " + sid + "\n- Seller: " + l.Seller.String() + "\n- Status: " + statusLabel(l.Status) +
		"\n- Opening ask: " + fmtInt(l.OpeningAsk) + " ugnot, step " + fmtInt(l.AskStep) + "\n- Seller agent: " + persona(l.Style) + "\n- Floor: not shown here\n"
	if l.Status == Open {
		out += "\nTo haggle, send your ceiling with the call:\n\n```\ngnokey maketx call -pkgpath <this realm> -func Haggle -args " + sid +
			" -args <openingBid> -args <bidStep> -args <steady|stubborn|eager> -send \"<ceiling>ugnot\" ...\n```\n"
	}
	if len(l.Talks) == 0 {
		return out + "\nNo negotiations yet.\n"
	}
	first := len(l.Talks) - showTalks
	if first < 0 {
		first = 0
	}
	if first > 0 {
		out += "\n" + strconv.Itoa(first) + " older negotiations not shown. Check any of them with `VerifyLog`.\n"
	}
	for i := first; i < len(l.Talks); i++ {
		t := l.Talks[i]
		out += "\n## Negotiation " + strconv.Itoa(i+1) + "\n\nBuyer " + t.Buyer.String() + " at block " + fmtInt(t.Height) + ", sending " + persona(t.Style) + "\n\n"
		for _, r := range t.Rounds {
			out += "- " + r + "\n"
		}
		if t.Deal {
			out += "\nResult: deal at **" + fmtInt(t.Price) + " ugnot**, buyer got " + fmtInt(t.Ceiling-t.Price) + " ugnot change\n"
		} else {
			out += "\nResult: no deal, buyer refunded " + fmtInt(t.Ceiling) + " ugnot\n"
		}
		out += "\nLog hash: `" + t.LogHash + "` (check it with `VerifyLog(" + sid + ", " + strconv.Itoa(i+1) + ")`)\n"
	}
	return out
}

func statusLabel(s Status) string {
	switch s {
	case Open:
		return "open"
	case Sold:
		return "sold"
	case Cancelled:
		return "cancelled"
	}
	return string(s)
}
