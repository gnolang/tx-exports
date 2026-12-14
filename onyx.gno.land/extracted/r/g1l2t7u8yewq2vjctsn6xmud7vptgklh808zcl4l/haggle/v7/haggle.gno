// Package haggle is an on-chain haggling market run by tavern agents.
//
// A seller lists an item with a floor price. A buyer locks a ceiling price
// in escrow. Two agents (one per side, each with a personality its human
// picked) trade offers round by round, never going past the limits their
// humans set. If they meet, the seller is paid and the buyer gets the
// change. If not, the buyer gets everything back. Every round is logged,
// the log is fingerprinted with sha256, and VerifyLog replays the whole
// negotiation from its inputs so anyone can check the agents played fair.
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
	denom       = "ugnot"
	maxRounds   = 10
	maxAmount   = 1_000_000_000_000_000 // 1 billion GNOT; keeps round math far from int64 overflow
	maxTalks    = 100                   // negotiations per listing; bounds storage
	maxTries    = 3                     // negotiations per buyer per listing; limits floor probing
	pageSize    = 20                    // listings shown per market page
	showTalks   = 5                     // newest negotiations shown on a listing page
	showRecent  = 5                     // recent deals shown on the home page
	maxItemName = 80
)

// Agent personalities: how each agent gives ground, round by round.
// Every strategy is deterministic and moves at most 3 steps a round.
const (
	Steady   = "steady"   // Sam: one step every round
	Stubborn = "stubborn" // Grum: holds firm for rounds 2-3, then two steps a round
	Eager    = "eager"    // Pip: two steps every round
	Mirror   = "mirror"   // Mo: one step, then copies the other side's last move (up to two steps)
	Closer   = "closer"   // Cleo: holds firm until round 7, then three steps a round
)

// agent describes one tavern character.
type agent struct {
	Style string
	Name  string
	Blurb string
}

// agents lists every personality in a fixed order (used for the leaderboard).
var agents = []agent{
	{Steady, "Sam the Steady", "one step every round"},
	{Stubborn, "Grum the Stubborn", "holds firm, then caves two steps a round"},
	{Eager, "Pip the Eager", "two steps every round"},
	{Mirror, "Mo the Mirror", "tit-for-tat: copies the other side's last move"},
	{Closer, "Cleo the Closer", "waits out six rounds, then rushes three steps a round"},
}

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
	Floor      int64 // lowest price the seller accepts (hidden on the page, readable in state)
	OpeningAsk int64 // seller agent's first ask
	AskStep    int64 // size of one seller step
	Style      string
	Status     Status
	Height     int64
	Talks      []*Talk
}

type Talk struct {
	Buyer      address
	Ceiling    int64 // highest price the buyer pays (locked in escrow)
	OpeningBid int64
	BidStep    int64
	Style      string
	Asks       []int64  // seller ask per round
	Bids       []int64  // buyer bid per round
	Rounds     []string // the human-readable log that is hashed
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
	talkCount   int
	tradeVolume int64
	// the Tavern Board
	bestCut    int64 // biggest percent below the opening ask
	bestCutID  int
	fastRounds int // fewest rounds to a deal
	fastID     int
	bigPrice   int64 // biggest deal
	bigID      int
	recent     []int // listing IDs of the newest deals, newest last
	// leaderboard: deals closed per personality, as seller and as buyer agent
	sellerWins [5]int
	buyerWins  [5]int
)

// ListItem puts an item up for haggling. Prices are in ugnot
// (1 GNOT = 1,000,000 ugnot). style picks the seller agent:
// steady, stubborn, eager, mirror or closer. Returns the listing ID.
func ListItem(cur realm, item string, floor, openingAsk, askStep int64, style string) int {
	item = strings.TrimSpace(item)
	if item == "" || len(item) > maxItemName {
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
	rememberPath(cur)
	l := &Listing{
		ID:         len(listings) + 1,
		Item:       item,
		Seller:     cur.Previous().Address(),
		Floor:      floor,
		OpeningAsk: openingAsk,
		AskStep:    askStep,
		Style:      style,
		Status:     Open,
		Height:     runtime.ChainHeight(),
	}
	listings = append(listings, l)
	openCount++
	chain.Emit("Listed", "id", strconv.Itoa(l.ID), "item", item, "style", style)
	return l.ID
}

// Haggle sends your buyer agent to negotiate for a listing.
// Send your ceiling price with the call (-send "<ceiling>ugnot").
// style picks your agent: steady, stubborn, eager, mirror or closer.
// The agents negotiate right away; you get your change or a full refund.
func Haggle(cur realm, id int, openingBid, bidStep int64, style string) string {
	if !cur.Previous().IsUserCall() {
		panic("call Haggle directly from a wallet or gnokey")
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
	if ceiling > maxAmount || bidStep > maxAmount {
		panic("amounts too large")
	}
	if openingBid <= 0 || bidStep <= 0 || openingBid > ceiling {
		panic("openingBid and bidStep must be positive, openingBid <= ceiling")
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
	talkCount++

	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	me := cur.Address()
	if !t.Deal {
		bnk.SendCoins(me, buyer, coins(ceiling))
		chain.Emit("NoDeal", "id", strconv.Itoa(id), "buyer", buyer.String(), "hash", t.LogHash)
		return "no deal, full refund of " + fmtInt(ceiling) + " ugnot, log hash " + t.LogHash
	}

	// Deal: update state first, then move the coins.
	l.Status = Sold
	openCount--
	dealCount++
	tradeVolume = addCapped(tradeVolume, t.Price)
	scoreBoard(l, t)
	bnk.SendCoins(me, l.Seller, coins(t.Price))
	change := ceiling - t.Price
	if change > 0 {
		bnk.SendCoins(me, buyer, coins(change))
	}
	chain.Emit("Deal", "id", strconv.Itoa(id), "buyer", buyer.String(), "price", fmtInt(t.Price), "hash", t.LogHash)
	return "deal at " + fmtInt(t.Price) + " ugnot in round " + strconv.Itoa(len(t.Rounds)) +
		", change " + fmtInt(change) + " ugnot, log hash " + t.LogHash
}

// Cancel lets the seller take an open listing down. No coins are held
// for an open listing, so nothing needs refunding.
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

// VerifyLog replays negotiation number talk (1-based) of a listing from its
// stored inputs (limits, steps, personalities) and checks that the replay
// gives exactly the stored rounds, result and sha256 log hash.
func VerifyLog(id, talk int) bool {
	l := mustGet(id)
	if talk < 1 || talk > len(l.Talks) {
		panic("no such negotiation")
	}
	t := l.Talks[talk-1]
	replay := &Talk{
		Buyer:      t.Buyer,
		Ceiling:    t.Ceiling,
		OpeningBid: t.OpeningBid,
		BidStep:    t.BidStep,
		Style:      t.Style,
	}
	negotiate(l, replay)
	if replay.Deal != t.Deal || replay.Price != t.Price || len(replay.Rounds) != len(t.Rounds) {
		return false
	}
	for i := range t.Rounds {
		if replay.Rounds[i] != t.Rounds[i] {
			return false
		}
	}
	return replay.LogHash == t.LogHash && hashLog(id, t) == t.LogHash
}

// negotiate runs the two agents. Round 1 is the opening ask and bid. In
// each later round both agents move at once: the seller agent lowers its
// ask (never below the floor), the buyer agent raises its bid (never above
// the ceiling). Once the bid meets the ask they settle at the midpoint,
// capped at the opening ask so a buyer never pays above the sticker price.
func negotiate(l *Listing, t *Talk) {
	ask := l.OpeningAsk
	bid := t.OpeningBid
	var askMoved, bidMoved int64 // how far each side moved last round, in ugnot
	for r := 0; r < maxRounds; r++ {
		if r > 0 {
			newAsk := ask - concession(l.Style, r, l.AskStep, bidMoved)
			if newAsk < l.Floor {
				newAsk = l.Floor
			}
			newBid := bid + concession(t.Style, r, t.BidStep, askMoved)
			if newBid > t.Ceiling {
				newBid = t.Ceiling
			}
			askMoved, bidMoved = ask-newAsk, newBid-bid
			ask, bid = newAsk, newBid
		}
		t.Asks = append(t.Asks, ask)
		t.Bids = append(t.Bids, bid)
		line := "round " + strconv.Itoa(r+1) + ": ask " + fmtInt(ask) + ", bid " + fmtInt(bid)
		if bid >= ask {
			price := (ask + bid) / 2
			if price > l.OpeningAsk {
				price = l.OpeningAsk
			}
			t.Deal = true
			t.Price = price
			t.Rounds = append(t.Rounds, line+" -> deal at "+fmtInt(price))
			break
		}
		t.Rounds = append(t.Rounds, line)
	}
	if !t.Deal {
		t.Rounds = append(t.Rounds, "no deal after "+strconv.Itoa(maxRounds)+" rounds")
	}
	t.LogHash = hashLog(l.ID, t)
}

// concession says how far (in ugnot) an agent moves in round r (r >= 1).
// step is the agent's own step size; otherMoved is how far the other side
// moved in the previous round (used by the mirror personality).
func concession(style string, r int, step, otherMoved int64) int64 {
	switch style {
	case Eager:
		return 2 * step
	case Stubborn:
		if r <= 2 {
			return 0
		}
		return 2 * step
	case Closer:
		if r <= 5 {
			return 0
		}
		return 3 * step
	case Mirror:
		if r == 1 {
			return step
		}
		if otherMoved > 2*step {
			return 2 * step
		}
		return otherMoved
	}
	return step // Steady
}

// scoreBoard updates the Tavern Board, leaderboard and recent deals.
func scoreBoard(l *Listing, t *Talk) {
	cut := (l.OpeningAsk - t.Price) * 100 / l.OpeningAsk
	if bestCutID == 0 || cut > bestCut {
		bestCut, bestCutID = cut, l.ID
	}
	if n := len(t.Rounds); fastID == 0 || n < fastRounds {
		fastRounds, fastID = n, l.ID
	}
	if bigID == 0 || t.Price > bigPrice {
		bigPrice, bigID = t.Price, l.ID
	}
	sellerWins[styleIndex(l.Style)]++
	buyerWins[styleIndex(t.Style)]++
	recent = append(recent, l.ID)
	if len(recent) > showRecent {
		recent = recent[len(recent)-showRecent:]
	}
}

func styleIndex(s string) int {
	for i, a := range agents {
		if a.Style == s {
			return i
		}
	}
	return -1
}

func mustStyle(s string) {
	if styleIndex(s) < 0 {
		panic("style must be steady, stubborn, eager, mirror or closer")
	}
}

// persona gives each personality its tavern character.
func persona(s string) string {
	if i := styleIndex(s); i >= 0 {
		return agents[i].Name
	}
	return s
}

func hashLog(id int, t *Talk) string {
	data := "listing " + strconv.Itoa(id) + "|buyer " + t.Buyer.String() + "|" + strings.Join(t.Rounds, "|")
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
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

// addCapped adds without wrapping past the int64 maximum.
func addCapped(a, b int64) int64 {
	const maxInt64 = int64(^uint64(0) >> 1)
	if a > maxInt64-b {
		return maxInt64
	}
	return a + b
}

func coins(n int64) chain.Coins { return chain.NewCoins(chain.NewCoin(denom, n)) }

func fmtInt(n int64) string { return strconv.FormatInt(n, 10) }
