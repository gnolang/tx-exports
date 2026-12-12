// Package veilbid is a sealed-bid auction with a commit–reveal opening.
//
// An ordinary on-chain auction leaks the thing that matters: every bid is a
// public transaction, so the moment the first bid lands the price is known to
// everyone and late bidders simply bid one unit more. Veilbid hides the number
// until bidding is over.
//
//	commit   h = sha256(price | salt) is posted together with the bid bond.
//	         The chain stores the hash; the price never appears in a transaction.
//	reveal   after the commit window closes, each bidder posts price and salt.
//	         The realm recomputes the hash and accepts the bid only if it matches.
//	settle   the highest revealed bid at or above the reserve wins. Bids that
//	         were never revealed forfeit their bond to the seller, which is what
//	         makes revealing cheaper than walking away.
//	pay      the winner sends the price; the realm forwards it to the seller in
//	         the same transaction and never holds the price in between.
//
// The bond is the only money the realm keeps for longer than one call: it is
// held from commit to settle and returned to every bidder who revealed honestly.
// Nothing in this file trusts a caller's word for an amount: the bond is read
// from the coins attached to the call, and a reveal is only as good as the hash
// the bidder committed to.
package veilbid

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Denom is the only coin this realm accepts and pays out.
const Denom = "ugnot"

const (
	MaxItemLen   = 120
	MaxTermsLen  = 600
	MaxSaltLen   = 64
	MaxBids      = 200
	MaxAuctions  = 500
	CommitHexLen = 64 // sha256 in lower-case hex
)

// Auction status. A live auction is "open" and its phase is derived from the
// chain height, so there is no phase timer the realm has to keep updating.
const (
	StatusOpen      = "open"
	StatusAwarded   = "awarded" // winner chosen, waiting for payment
	StatusSold      = "sold"
	StatusUnsold    = "unsold"
	StatusCancelled = "cancelled"
)

// Bid is one sealed bid. Commitment is what the chain sees during the commit
// window; Price and Salt only become public at reveal.
type Bid struct {
	Index        int
	Bidder       address
	Commitment   string
	Bond         int64
	CommitHeight int64
	Revealed     bool
	Price        int64
	RevealHeight int64
	Forfeited    bool // bond went to the seller because the bid was never revealed
	Defaulted    bool // was the winner and did not pay in time
}

// Auction is one item on the block.
type Auction struct {
	ID           int
	Seller       address
	Item         string
	Terms        string
	Reserve      int64 // minimum acceptable price; 0 means no reserve
	Bond         int64 // ugnot required with each commit
	CommitBlocks int64
	RevealBlocks int64
	PayBlocks    int64
	OpenHeight   int64
	Status       string
	Winner       address
	Price        int64
	PayEnd       int64
	Defaults     int
	Bids         []*Bid
	CreatedAt    time.Time
}

// CommitEnd is the last height at which a commit is accepted, exclusive.
func (a *Auction) CommitEnd() int64 { return a.OpenHeight + a.CommitBlocks }

// RevealEnd is the last height at which a reveal is accepted, exclusive.
func (a *Auction) RevealEnd() int64 { return a.CommitEnd() + a.RevealBlocks }

// sealedCount is how many bids are still hidden.
func (a *Auction) sealedCount() int {
	n := 0
	for _, b := range a.Bids {
		if !b.Revealed {
			n++
		}
	}
	return n
}

// revealedCount is how many bids have been opened.
func (a *Auction) revealedCount() int {
	n := 0
	for _, b := range a.Bids {
		if b.Revealed {
			n++
		}
	}
	return n
}

// noAddress is what an auction's Winner holds until somebody wins it.
var noAddress address

var (
	auctions []*Auction

	// clock is the chain height. It is a variable so tests can move time
	// forward without mining blocks; on chain it is always the real height.
	clock = runtime.ChainHeight
)

// HeightNow is the height this realm reads its clock at. Clients use it to know
// where the commit, reveal and payment windows stand without guessing.
func HeightNow() int64 { return clock() }

// ---------- crossing functions: chain work only ----------

// Open starts an auction and returns its id. The seller sets the reserve, the
// bond every bid must carry, and the length of the three windows in blocks.
func Open(cur realm, item string, terms string, reserve int64, bond int64, commitBlocks int64, revealBlocks int64, payBlocks int64) int {
	assertUserCall(cur)
	return openAuction(cur.Previous().Address(), item, terms, reserve, bond, commitBlocks, revealBlocks, payBlocks, clock(), time.Now())
}

// Commit posts a sealed bid during the commit window. The bid bond must be
// attached to the call exactly as the seller set it; the realm reads it from the
// coins that arrived, never from an argument.
func Commit(cur realm, id int, commitment string) {
	assertUserCall(cur)
	commitBid(getAuction(id), cur.Previous().Address(), commitment, unsafe.OriginSend().AmountOf(Denom), clock())
}

// Reveal opens a committed bid during the reveal window. Price and salt must
// hash to the commitment posted at commit time.
func Reveal(cur realm, id int, price int64, salt string) {
	assertUserCall(cur)
	revealBid(getAuction(id), cur.Previous().Address(), price, salt, clock())
}

// Settle closes bidding, returns every honest bond, forfeits the rest to the
// seller, and awards the item to the best revealed bid. Only the seller may
// close, and only after the reveal window has ended. It returns the winning
// price, or 0 when nothing met the reserve.
func Settle(cur realm, id int) int64 {
	assertUserCall(cur)
	a := getAuction(id)
	for _, t := range settleRules(a, cur.Previous().Address(), clock()) {
		send(cur, t.To, t.Amount)
	}
	return a.Price
}

// Pay settles the bill: the winner attaches the winning price, the realm hands
// it to the seller in this same transaction and marks the auction sold.
func Pay(cur realm, id int) int64 {
	assertUserCall(cur)
	sent := unsafe.OriginSend().AmountOf(Denom)
	for _, t := range payRules(getAuction(id), cur.Previous().Address(), sent, clock()) {
		send(cur, t.To, t.Amount)
	}
	return sent
}

// Resettle moves an unpaid award to the next best revealed bid. The winner who
// did not pay keeps the default on their record. Anybody may trigger it once the
// payment window has passed, so a seller cannot strand an auction by silence.
func Resettle(cur realm, id int) int64 {
	assertUserCall(cur)
	return resettleRules(getAuction(id), clock())
}

// Cancel withdraws an auction that has no bids yet, during the commit window.
func Cancel(cur realm, id int) {
	assertUserCall(cur)
	a := getAuction(id)
	if a.Seller != cur.Previous().Address() {
		panic("only the seller may cancel")
	}
	if a.Status != StatusOpen || len(a.Bids) > 0 {
		panic("an auction with bids cannot be cancelled")
	}
	if clock() >= a.CommitEnd() {
		panic("the commit window has already closed")
	}
	a.Status = StatusCancelled
}

// ---------- rules ----------

// openAuction validates an auction and appends it.
func openAuction(seller address, item string, terms string, reserve int64, bond int64, commitBlocks int64, revealBlocks int64, payBlocks int64, h int64, now time.Time) int {
	item = cleanLine(item, MaxItemLen)
	if item == "" {
		panic("the item needs a name")
	}
	terms = cleanLine(terms, MaxTermsLen)
	if reserve < 0 {
		panic("the reserve cannot be negative")
	}
	if bond < 0 {
		panic("the bond cannot be negative")
	}
	if commitBlocks < 1 || revealBlocks < 1 || payBlocks < 1 {
		panic("every window must be at least one block long")
	}
	if len(auctions) >= MaxAuctions {
		panic("too many auctions on this realm")
	}

	a := &Auction{
		ID:           len(auctions) + 1,
		Seller:       seller,
		Item:         item,
		Terms:        terms,
		Reserve:      reserve,
		Bond:         bond,
		CommitBlocks: commitBlocks,
		RevealBlocks: revealBlocks,
		PayBlocks:    payBlocks,
		OpenHeight:   h,
		Status:       StatusOpen,
		CreatedAt:    now,
	}
	auctions = append(auctions, a)
	return a.ID
}

// commitBid seals one bid. A bidder may hold only one bid per auction: a second
// commit would either need a second bond or silently replace the first, and both
// make the bond meaningless.
func commitBid(a *Auction, bidder address, commitment string, sent int64, h int64) {
	if a.Status != StatusOpen {
		panic("this auction is no longer taking bids")
	}
	if h >= a.CommitEnd() {
		panic("the commit window has closed")
	}
	if bidder == a.Seller {
		panic("the seller cannot bid on their own auction")
	}
	if len(a.Bids) >= MaxBids {
		panic("this auction has too many bids")
	}
	for _, b := range a.Bids {
		if b.Bidder == bidder {
			panic("one sealed bid per address; reveal or withdraw before bidding again")
		}
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if !isHex64(commitment) {
		panic("the commitment must be 64 hex characters: sha256(price|salt)")
	}
	if sent != a.Bond {
		panic("the bid must carry the bond of " + strconv.FormatInt(a.Bond, 10) + " ugnot")
	}
	a.Bids = append(a.Bids, &Bid{
		Index:        len(a.Bids) + 1,
		Bidder:       bidder,
		Commitment:   commitment,
		Bond:         sent,
		CommitHeight: h,
	})
}

// revealBid opens a sealed bid and returns the price it established.
func revealBid(a *Auction, bidder address, price int64, salt string, h int64) int64 {
	if a.Status != StatusOpen {
		panic("this auction is no longer open")
	}
	if h < a.CommitEnd() {
		panic("the reveal window has not opened yet")
	}
	if h >= a.RevealEnd() {
		panic("the reveal window has closed; an unrevealed bid forfeits its bond")
	}
	b := bidOf(a, bidder)
	if b == nil {
		panic("no sealed bid from this address")
	}
	if b.Revealed {
		panic("this bid is already open")
	}
	if price < 0 {
		panic("the price cannot be negative")
	}
	if len(salt) > MaxSaltLen {
		panic("the salt is too long")
	}
	if !strings.EqualFold(CommitHash(price, salt), b.Commitment) {
		panic("price and salt do not match the commitment")
	}
	b.Revealed = true
	b.Price = price
	b.RevealHeight = h
	return price
}

// Transfer is one payment the rule decided on, performed by the crossing
// function that called it. Keeping payouts out of the rules means every rule can
// be tested without a chain, and the caller performs exactly what the rule says.
type Transfer struct {
	To     address
	Amount int64
}

// settleRules ends the auction: every honest bond goes back to its bidder, every
// sealed bid that was never opened forfeits its bond to the seller, and the best
// revealed bid is awarded the item.
func settleRules(a *Auction, sender address, h int64) []Transfer {
	if a.Seller != sender {
		panic("only the seller may settle")
	}
	if a.Status != StatusOpen {
		panic("this auction is already closed")
	}
	if h < a.RevealEnd() {
		panic("the reveal window is still open")
	}

	// Bonds are settled first, so the award below cannot leave money behind.
	var out []Transfer
	for _, b := range a.Bids {
		if b.Bond <= 0 {
			continue
		}
		if b.Revealed {
			out = append(out, Transfer{To: b.Bidder, Amount: b.Bond})
		} else {
			b.Forfeited = true
			out = append(out, Transfer{To: a.Seller, Amount: b.Bond})
		}
		b.Bond = 0
	}

	best := bestBid(a)
	if best == nil {
		a.Status = StatusUnsold
		return out
	}
	award(a, best, h)
	return out
}

// payRules takes the winning price from the winner and names the seller as its
// destination.
func payRules(a *Auction, sender address, sent int64, h int64) []Transfer {
	if a.Status != StatusAwarded {
		panic("this auction is not waiting for a payment")
	}
	if sender != a.Winner {
		panic("only the winning bidder may pay")
	}
	if h > a.PayEnd {
		panic("the payment window has closed; the sale can be resettled")
	}
	if sent != a.Price {
		panic("attach exactly the winning price: " + strconv.FormatInt(a.Price, 10) + " ugnot")
	}
	a.Status = StatusSold
	if a.Price <= 0 {
		return nil
	}
	return []Transfer{{To: a.Seller, Amount: a.Price}}
}

// resettleRules drops an unpaid winner and awards the item to the next best
// revealed bid, or marks it unsold when nobody is left. A resettled sale needs
// no bond movement: every bond was already returned or forfeited at settle.
func resettleRules(a *Auction, h int64) int64 {
	if a.Status != StatusAwarded {
		panic("this auction is not waiting for a payment")
	}
	if h <= a.PayEnd {
		panic("the payment window is still open")
	}
	if prev := bidOf(a, a.Winner); prev != nil {
		prev.Defaulted = true
	}
	a.Defaults++
	a.Winner = noAddress
	a.Price = 0

	best := bestBid(a)
	if best == nil {
		a.Status = StatusUnsold
		return 0
	}
	award(a, best, h)
	return a.Price
}

// award hands the item to b and starts the payment clock.
func award(a *Auction, b *Bid, h int64) {
	a.Status = StatusAwarded
	a.Winner = b.Bidder
	a.Price = b.Price
	a.PayEnd = h + a.PayBlocks
}

// bestBid returns the highest revealed bid at or above the reserve that has not
// already defaulted. Equal prices go to the bid that was revealed first, then to
// the earlier commitment, so the tie-break is verifiable from the record.
func bestBid(a *Auction) *Bid {
	var best *Bid
	for _, b := range a.Bids {
		if !b.Revealed || b.Defaulted || b.Price < a.Reserve {
			continue
		}
		if best == nil {
			best = b
			continue
		}
		if b.Price > best.Price {
			best = b
			continue
		}
		if b.Price == best.Price {
			if b.RevealHeight < best.RevealHeight {
				best = b
				continue
			}
			if b.RevealHeight == best.RevealHeight && b.Index < best.Index {
				best = b
			}
		}
	}
	return best
}

// ranked returns every bid that can still win, best first.
func ranked(a *Auction) []*Bid {
	var out []*Bid
	used := make([]bool, len(a.Bids)+1)
	for {
		var pick *Bid
		for _, b := range a.Bids {
			if used[b.Index] || !b.Revealed || b.Defaulted || b.Price < a.Reserve {
				continue
			}
			if pick == nil || better(b, pick) {
				pick = b
			}
		}
		if pick == nil {
			return out
		}
		used[pick.Index] = true
		out = append(out, pick)
	}
}

// better reports whether b ranks above c.
func better(b *Bid, c *Bid) bool {
	if b.Price != c.Price {
		return b.Price > c.Price
	}
	if b.RevealHeight != c.RevealHeight {
		return b.RevealHeight < c.RevealHeight
	}
	return b.Index < c.Index
}

// bidOf returns the sealed bid placed by addr, or nil.
func bidOf(a *Auction, addr address) *Bid {
	for _, b := range a.Bids {
		if b.Bidder == addr {
			return b
		}
	}
	return nil
}

// getAuction returns auction id, which starts at 1.
func getAuction(id int) *Auction {
	if id < 1 || id > len(auctions) {
		panic("no such auction")
	}
	return auctions[id-1]
}

// send moves ugnot out of the realm to addr.
func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		to,
		chain.Coins{chain.NewCoin(Denom, amount)},
	)
}

// assertUserCall keeps other realms from driving this one on a user's behalf.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("this function can only be called by a user")
	}
}

// CommitHash is the value a bidder posts to seal a bid. Clients call it with the
// same price and salt they will later reveal.
func CommitHash(price int64, salt string) string {
	sum := sha256.Sum256([]byte(strconv.FormatInt(price, 10) + "|" + salt))
	return hex.EncodeToString(sum[:])
}

// isHex64 reports whether s is exactly 64 lower-case hex characters.
func isHex64(s string) bool {
	if len(s) != CommitHexLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') {
			continue
		}
		return false
	}
	return true
}

// cleanLine trims, drops control characters and newlines, and caps the length.
func cleanLine(s string, max int) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	n := 0
	for _, r := range s {
		if r == '\n' || r == '\r' || r == '\t' {
			r = ' '
		}
		if r < 0x20 || r == 0x7f {
			continue
		}
		if n >= max {
			break
		}
		b.WriteRune(r)
		n++
	}
	return strings.TrimSpace(b.String())
}

// ShortAddr renders an address as its first ten and last four characters.
func ShortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "…" + s[len(s)-4:]
}
