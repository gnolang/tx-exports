// Package gavel is a sealed-bid auction house for Gno.land.
//
// A public chain has no secrets: every transaction, and every coin amount, is
// visible before an auction closes. An open ascending auction on such a chain
// is a race, not a market — whoever bids last, knowing everyone else's maximum,
// wins. Gavel removes the race instead of trying to win it.
//
//  1. Commit. A bidder sends only a hash: sha256(id|bidder|amount|salt). The
//     bond is the same fixed amount for every bidder, because a bond sized to
//     the bid would publish the bid it is supposed to hide.
//  2. Reveal. Commitments close, then bidders publish (amount, salt) and escrow
//     the amount in the same call. The hash is recomputed from those fields; a
//     commitment that does not open to its own hash is not a bid.
//  3. Settle. Anyone can settle. The highest revealed bid wins and pays the
//     second-highest revealed bid (Vickrey), so bidding your true value is the
//     best available strategy: you never pay more than you said you would, and
//     bidding low only loses auctions you would have won.
//
// Money rules — exact integers, no floats, no rounding:
//   - The realm holds exactly what it owes: bonds plus revealed amounts.
//   - A loser is refunded its amount and its bond. The winner is refunded
//     amount-minus-price, plus its bond.
//   - A commitment that is never revealed forfeits its bond to the seller. That
//     is what stops a bidder from opening a commitment only once winning is
//     already certain, which would deny the seller the second price.
//   - After settlement the realm's balance is zero. Nothing is stranded.
//
// The seller may not bid: a bidder who is also the seller can push the second
// price up at no risk.
package gavel

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"
)

const (
	// Bond is the fixed deposit every commitment carries. Same for every
	// bidder and every amount, on purpose: see the package comment.
	Bond int64 = 1_000_000 // 1 GNOT, in ugnot

	// MaxBidsPerAuction bounds the work settlement does, and so its gas.
	MaxBidsPerAuction = 64

	// Window bounds, in seconds.
	MinWindow int64 = 60
	MaxWindow int64 = 30 * 24 * 60 * 60

	MaxTitleLen       = 96
	MaxDescriptionLen = 2000
	MaxSaltLen        = 64

	// Denom is the only coin this realm accepts.
	Denom = "ugnot"

	// PkgPath is where this realm is deployed. Only the copy-paste commands on
	// the rendered page need it; in-page links are relative.
	PkgPath = "gno.land/r/g1jdrt9hdsw88kfxcy4z3desg0ftmx7sg27rxt4y/gavel/v2"
)

// Bid is one sealed commitment and, after reveal, the bid behind it.
type Bid struct {
	Bidder     address
	Commitment string // hex sha256 of the commitment preimage
	Revealed   bool
	Amount     int64 // ugnot; zero until revealed
	RevealedAt int64 // unix seconds
}

// Auction is one sale.
type Auction struct {
	ID          uint64
	Seller      address
	Title       string
	Description string
	Reserve     int64 // ugnot; the seller's own bid, always >= 1
	CommitEnd   int64 // unix seconds
	RevealEnd   int64 // unix seconds
	CreatedAt   int64

	Bids []*Bid

	Settled   bool
	Sold      bool
	Winner    address
	Price     int64 // ugnot paid by the winner at settlement
	Forfeited int64 // bonds kept by the seller from unrevealed commitments
}

var (
	auctions []*Auction
	byID     = map[uint64]*Auction{}
	lastID   uint64
)

// ---------------------------------------------------------------- phases

// Phase names the state of an auction at time now (unix seconds).
func (a *Auction) Phase(now int64) string {
	switch {
	case a.Settled && a.Sold:
		return "sold"
	case a.Settled:
		return "unsold"
	case now < a.CommitEnd:
		return "committing"
	case now < a.RevealEnd:
		return "revealing"
	default:
		return "settling"
	}
}

// ---------------------------------------------------------------- writes

// CreateAuction opens a sealed-bid auction. The caller is the seller.
func CreateAuction(cur realm, title, description string, reserve, commitEnd, revealEnd int64) uint64 {
	assertUserCall(cur)
	now := time.Now().Unix()
	require(len(title) > 0 && len(title) <= MaxTitleLen, "title must be 1..96 bytes")
	require(len(description) <= MaxDescriptionLen, "description must be at most 2000 bytes")
	require(reserve >= 1, "reserve must be at least 1 ugnot")
	require(commitEnd >= now+MinWindow, "commit window must be at least 60s")
	require(revealEnd >= commitEnd+MinWindow, "reveal window must be at least 60s")
	require(revealEnd <= now+MaxWindow, "auction must end within 30 days")

	lastID++
	a := &Auction{
		ID:          lastID,
		Seller:      cur.Previous().Address(),
		Title:       title,
		Description: description,
		Reserve:     reserve,
		CommitEnd:   commitEnd,
		RevealEnd:   revealEnd,
		CreatedAt:   now,
	}
	auctions = append(auctions, a)
	byID[a.ID] = a

	chain.Emit("AuctionCreated",
		"id", strconv.FormatUint(a.ID, 10),
		"seller", a.Seller.String(),
		"reserve", strconv.FormatInt(a.Reserve, 10),
	)
	return a.ID
}

// CommitBid seals a bid. It must send exactly Bond; nothing about the bid is
// recoverable from the size of the commitment.
func CommitBid(cur realm, auctionID uint64, commitment string) {
	assertUserCall(cur)
	a := mustAuction(auctionID)
	now := time.Now().Unix()
	require(!a.Settled, "auction is already settled")
	require(now < a.CommitEnd, "commit phase is closed")
	require(len(a.Bids) < MaxBidsPerAuction, "auction is full")

	bidder := cur.Previous().Address()
	require(bidder != a.Seller, "the seller may not bid")
	require(isHex64(commitment), "commitment must be 64 lowercase hex characters")
	require(!a.hasBidder(bidder), "this address already committed a bid to this auction")
	requireCoin(unsafe.OriginSend(), Bond, "commit must send exactly the bond")

	a.Bids = append(a.Bids, &Bid{Bidder: bidder, Commitment: commitment})

	chain.Emit("BidCommitted",
		"id", strconv.FormatUint(a.ID, 10),
		"bidder", bidder.String(),
		"commitment", commitment,
	)
}

// RevealBid opens a commitment: it publishes the bid in the same call that
// escrows it, so the realm never takes the bid on trust.
func RevealBid(cur realm, auctionID uint64, amount int64, salt string) {
	assertUserCall(cur)
	a := mustAuction(auctionID)
	now := time.Now().Unix()
	require(!a.Settled, "auction is already settled")
	require(now >= a.CommitEnd, "commit phase is still open")
	require(now < a.RevealEnd, "reveal phase is closed")
	require(amount > 0, "bid amount must be positive")
	require(len(salt) > 0 && len(salt) <= MaxSaltLen, "salt must be 1..64 bytes")

	bidder := cur.Previous().Address()
	b := a.bidOf(bidder)
	require(b != nil, "no commitment from this address")
	require(!b.Revealed, "this commitment is already revealed")
	require(b.Commitment == CommitHash(auctionID, bidder, amount, salt),
		"commitment does not open to the revealed bid")
	requireCoin(unsafe.OriginSend(), amount, "reveal must send exactly the bid amount")

	b.Revealed = true
	b.Amount = amount
	b.RevealedAt = now

	chain.Emit("BidRevealed",
		"id", strconv.FormatUint(a.ID, 10),
		"bidder", bidder.String(),
		"amount", strconv.FormatInt(amount, 10),
	)
}

// Settle closes the auction and moves every coin it holds. Callable by anyone
// once the reveal window has passed: what each party is owed follows from the
// bids alone, so it does not matter who sends the transaction.
func Settle(cur realm, auctionID uint64) {
	a := mustAuction(auctionID)
	now := time.Now().Unix()
	require(!a.Settled, "auction is already settled")
	require(now >= a.RevealEnd, "reveal window is still open")

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()

	winner, price := a.outcome()
	paid := int64(0)
	if a.Sold {
		paid = price
	}

	for _, b := range a.Bids {
		if !b.Revealed {
			a.Forfeited += Bond
			continue
		}
		refund := b.Amount + Bond
		if a.Sold && b.Bidder == winner {
			refund = b.Amount - paid + Bond
		}
		if refund > 0 {
			banker_.SendCoins(realmAddr, b.Bidder, chain.Coins{chain.NewCoin(Denom, refund)})
		}
	}

	toSeller := paid + a.Forfeited
	if toSeller > 0 {
		banker_.SendCoins(realmAddr, a.Seller, chain.Coins{chain.NewCoin(Denom, toSeller)})
	}

	a.Settled = true
	a.Winner = winner
	a.Price = paid

	chain.Emit("AuctionSettled",
		"id", strconv.FormatUint(a.ID, 10),
		"sold", strconv.FormatBool(a.Sold),
		"winner", a.Winner.String(),
		"price", strconv.FormatInt(a.Price, 10),
	)
}

// cand is one revealed bid that clears the reserve, plus the tie-break keys.
type cand struct {
	b    *Bid
	time int64
	idx  int
}

// outcome picks the winner and the price from the revealed bids and writes
// Sold/Winner. Highest wins; price is the second-highest eligible bid, or the
// reserve when only one bid qualifies. Equal bids are ordered by reveal time,
// then by commit order, so settlement is deterministic.
func (a *Auction) outcome() (address, int64) {
	var elig []cand
	for i, b := range a.Bids {
		if b.Revealed && b.Amount >= a.Reserve {
			elig = append(elig, cand{b, b.RevealedAt, i})
		}
	}
	if len(elig) == 0 {
		a.Sold = false
		return address(""), 0
	}
	// Insertion sort: at most 64 entries, and it keeps the code obvious.
	for i := 1; i < len(elig); i++ {
		for j := i; j > 0 && lessCand(elig[j], elig[j-1]); j-- {
			elig[j], elig[j-1] = elig[j-1], elig[j]
		}
	}
	best := elig[0]
	price := a.Reserve
	if len(elig) > 1 {
		price = elig[1].b.Amount
	}
	a.Sold = true
	return best.b.Bidder, price
}

func lessCand(a, b cand) bool {
	if a.b.Amount != b.b.Amount {
		return a.b.Amount > b.b.Amount
	}
	if a.time != b.time {
		return a.time < b.time
	}
	return a.idx < b.idx
}

// ---------------------------------------------------------------- reads

// CommitHash builds the commitment preimage, id|bidder|amount|salt, and hashes
// it. Exported so clients can build a commitment with the same function the
// chain verifies it with.
func CommitHash(auctionID uint64, bidder address, amount int64, salt string) string {
	pre := strconv.FormatUint(auctionID, 10) + "|" + bidder.String() + "|" +
		strconv.FormatInt(amount, 10) + "|" + salt
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// GetAuction returns a snapshot of one auction for clients and tests.
func GetAuction(id uint64) *Auction {
	a, ok := byID[id]
	require(ok, "auction not found")
	return a
}

// AuctionCount is the number of auctions ever created.
func AuctionCount() int { return len(auctions) }

// ---------------------------------------------------------------- helpers

func assertUserCall(cur realm) {
	require(cur.Previous().IsUserCall(), "only a direct user call (maketx call) is accepted")
}

func require(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}

func mustAuction(id uint64) *Auction {
	a, ok := byID[id]
	require(ok, "auction not found")
	return a
}

func (a *Auction) hasBidder(addr address) bool {
	for _, b := range a.Bids {
		if b.Bidder == addr {
			return true
		}
	}
	return false
}

func (a *Auction) bidOf(addr address) *Bid {
	for _, b := range a.Bids {
		if b.Bidder == addr {
			return b
		}
	}
	return nil
}

func requireCoin(sent chain.Coins, want int64, msg string) {
	require(len(sent) == 1 && sent[0].Denom == Denom && sent[0].Amount == want, msg)
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}
