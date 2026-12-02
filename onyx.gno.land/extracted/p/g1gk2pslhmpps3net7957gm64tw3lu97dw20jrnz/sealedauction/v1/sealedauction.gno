// Package sealedauction implements the bookkeeping of a sealed-bid
// (commit-reveal) auction, in first-price or second-price (Vickrey) mode.
//
// It is pure logic: it never moves coins or tokens. A realm owns the
// escrow, feeds deposits in, and acts on the amounts this package returns.
// That keeps the rules reusable by any realm that wants sealed bids for
// whatever it is selling (NFTs, names, slots...).
//
// Lifecycle:
//
//	Commit  (now < CommitEnd)              bidder sends hash + over-deposit
//	Reveal  (CommitEnd <= now < RevealEnd) bidder discloses bid + salt
//	Settle  (now >= RevealEnd)             winner and price are fixed
//	Claim   (after Settle)                 each bidder pulls back its refund
//
// Every state change is O(1): no step iterates over the bidders, so no
// single transaction can be made to run out of gas by a crowded auction.
package sealedauction

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// HashDomain prefixes every commitment so a hash made for this protocol
// can never be confused with one made for another.
const HashDomain = "hushbid/v1"

// PenaltyBps is the share of the deposit (in basis points) forfeited to
// the seller by a bidder who commits but never reveals.
const PenaltyBps = 1000 // 10%

// StandardTiers are the only deposits accepted when an auction uses
// standard deposits (1-2-5 series, in ugnot). Every bidder whose bid falls
// in the same band sends the same deposit, so a deposit tells observers
// only the band, not the bid: everyone bidding 21..50 GNOT deposits 50.
var StandardTiers = []int64{
	1_000_000, 2_000_000, 5_000_000,
	10_000_000, 20_000_000, 50_000_000,
	100_000_000, 200_000_000, 500_000_000,
	1_000_000_000, 2_000_000_000, 5_000_000_000,
	10_000_000_000,
}

// IsStandardTier reports whether deposit is one of StandardTiers.
func IsStandardTier(deposit int64) bool {
	for _, t := range StandardTiers {
		if t == deposit {
			return true
		}
	}
	return false
}

// TierFor is the smallest standard deposit that covers bid (0 if none).
func TierFor(bid int64) int64 {
	for _, t := range StandardTiers {
		if t >= bid {
			return t
		}
	}
	return 0
}

type Phase int

const (
	PhaseCommit Phase = iota
	PhaseReveal
	PhaseSettleable
	PhaseSettled
	PhaseCancelled
)

func (p Phase) String() string {
	switch p {
	case PhaseCommit:
		return "commit"
	case PhaseReveal:
		return "reveal"
	case PhaseSettleable:
		return "awaiting settle"
	case PhaseSettled:
		return "settled"
	case PhaseCancelled:
		return "cancelled"
	}
	return "unknown"
}

var (
	ErrWrongPhase      = errors.New("action not allowed in the current phase")
	ErrBadHash         = errors.New("hash must be 64 lowercase hex characters")
	ErrAlreadyCommited = errors.New("bidder already committed")
	ErrSellerBid       = errors.New("seller cannot bid on own auction")
	ErrDepositTooLow   = errors.New("deposit must be at least the reserve price")
	ErrAuctionFull     = errors.New("auction reached max bidders")
	ErrNoCommit        = errors.New("no commitment for this bidder")
	ErrAlreadyRevealed = errors.New("bid already revealed")
	ErrHashMismatch    = errors.New("bid and salt do not match the commitment")
	ErrBidAboveDeposit = errors.New("revealed bid exceeds the deposit")
	ErrBadBid          = errors.New("bid must be positive")
	ErrAlreadyClaimed  = errors.New("refund already claimed")
	ErrNotSeller       = errors.New("only the seller can do this")
	ErrHasBids         = errors.New("auction already has commitments")
	ErrBadParams       = errors.New("invalid auction parameters")
	ErrNonStandard     = errors.New("this auction only accepts standard deposits (1, 2, 5, 10, 20, 50... GNOT)")
)

// Bid is one bidder's sealed commitment and, once revealed, its amount.
type Bid struct {
	Bidder   address
	Hash     string
	Deposit  int64
	Seq      int // commit order, used to break ties (earlier wins)
	Revealed bool
	Amount   int64
	Claimed  bool
}

// Result is what a realm must execute when an auction settles.
type Result struct {
	HasWinner      bool
	Winner         address
	Price          int64 // what the winner pays
	SellerProceeds int64 // price + forfeited penalties
}

type Auction struct {
	ID         string
	Seller     address
	Reserve    int64
	CommitEnd  time.Time
	RevealEnd  time.Time
	Vickrey    bool
	MaxBidders int
	// StandardDeposits restricts deposits to StandardTiers.
	StandardDeposits bool

	bids        avl.Tree // bidder address -> *Bid
	seq         int
	revealed    int
	winner      *Bid
	second      int64 // second-highest revealed bid >= reserve (0 if none)
	penaltyPool int64 // penalties of bidders who have not revealed (yet)
	settled     bool
	cancelled   bool
	result      Result
}

// New creates an auction. Times are absolute; the realm decides them.
func New(id string, seller address, reserve int64, commitEnd, revealEnd time.Time, vickrey bool, maxBidders int) (*Auction, error) {
	if id == "" || reserve <= 0 || maxBidders <= 0 || !revealEnd.After(commitEnd) {
		return nil, ErrBadParams
	}
	return &Auction{
		ID:         id,
		Seller:     seller,
		Reserve:    reserve,
		CommitEnd:  commitEnd,
		RevealEnd:  revealEnd,
		Vickrey:    vickrey,
		MaxBidders: maxBidders,
	}, nil
}

// CommitHash is the commitment a bidder must submit:
//
//	hex(sha256("hushbid/v1|<auctionID>|<bid>|<salt>|<bidder>"))
//
// Binding the auction ID stops a commitment from being replayed in another
// auction; binding the bidder address stops someone from copying a visible
// commitment and revealing it as their own.
func CommitHash(auctionID string, bid int64, salt string, bidder address) string {
	pre := HashDomain + "|" + auctionID + "|" + strconv.FormatInt(bid, 10) + "|" + salt + "|" + bidder.String()
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// Penalty is what a non-revealing bidder forfeits.
func Penalty(deposit int64) int64 {
	return deposit/10000*PenaltyBps + deposit%10000*PenaltyBps/10000
}

func (a *Auction) Phase(now time.Time) Phase {
	switch {
	case a.cancelled:
		return PhaseCancelled
	case a.settled:
		return PhaseSettled
	case now.Before(a.CommitEnd):
		return PhaseCommit
	case now.Before(a.RevealEnd):
		return PhaseReveal
	}
	return PhaseSettleable
}

// Commit records a sealed bid. deposit must be >= the real bid; depositing
// more than you intend to bid is what hides the bid, since deposits are
// public.
func (a *Auction) Commit(now time.Time, bidder address, hash string, deposit int64) error {
	if a.Phase(now) != PhaseCommit {
		return ErrWrongPhase
	}
	if bidder == a.Seller {
		return ErrSellerBid
	}
	if !isHash(hash) {
		return ErrBadHash
	}
	if deposit < a.Reserve {
		return ErrDepositTooLow
	}
	if a.StandardDeposits && !IsStandardTier(deposit) {
		return ErrNonStandard
	}
	if a.bids.Has(bidder.String()) {
		return ErrAlreadyCommited
	}
	if a.bids.Size() >= a.MaxBidders {
		return ErrAuctionFull
	}
	a.seq++
	a.bids.Set(bidder.String(), &Bid{Bidder: bidder, Hash: hash, Deposit: deposit, Seq: a.seq})
	a.penaltyPool += Penalty(deposit)
	return nil
}

// Reveal opens a sealed bid. A bid below the reserve is a valid reveal (it
// gets its full deposit back) but cannot win.
func (a *Auction) Reveal(now time.Time, bidder address, bid int64, salt string) error {
	if a.Phase(now) != PhaseReveal {
		return ErrWrongPhase
	}
	b := a.getBid(bidder)
	if b == nil {
		return ErrNoCommit
	}
	if b.Revealed {
		return ErrAlreadyRevealed
	}
	if bid <= 0 {
		return ErrBadBid
	}
	if CommitHash(a.ID, bid, salt, bidder) != b.Hash {
		return ErrHashMismatch
	}
	if bid > b.Deposit {
		return ErrBidAboveDeposit
	}
	b.Revealed = true
	b.Amount = bid
	a.revealed++
	a.penaltyPool -= Penalty(b.Deposit)

	if bid < a.Reserve {
		return nil
	}
	w := a.winner
	switch {
	case w == nil:
		a.winner = b
	case bid > w.Amount || (bid == w.Amount && b.Seq < w.Seq):
		a.second = w.Amount
		a.winner = b
	case bid > a.second:
		a.second = bid
	}
	return nil
}

// Settle fixes the outcome. Anyone may trigger it once reveal is over.
func (a *Auction) Settle(now time.Time) (Result, error) {
	if a.Phase(now) != PhaseSettleable {
		return Result{}, ErrWrongPhase
	}
	a.settled = true
	r := Result{SellerProceeds: a.penaltyPool}
	if a.winner != nil {
		r.HasWinner = true
		r.Winner = a.winner.Bidder
		r.Price = a.winner.Amount
		if a.Vickrey {
			r.Price = a.second
			if r.Price < a.Reserve {
				r.Price = a.Reserve
			}
		}
		r.SellerProceeds += r.Price
	}
	a.result = r
	return r, nil
}

// Claim returns what bidder gets back and marks it paid:
// winner: deposit - price; other revealers: deposit;
// non-revealers: deposit - penalty.
func (a *Auction) Claim(bidder address) (int64, error) {
	if !a.settled {
		return 0, ErrWrongPhase
	}
	b := a.getBid(bidder)
	if b == nil {
		return 0, ErrNoCommit
	}
	if b.Claimed {
		return 0, ErrAlreadyClaimed
	}
	b.Claimed = true
	switch {
	case !b.Revealed:
		return b.Deposit - Penalty(b.Deposit), nil
	case a.result.HasWinner && bidder == a.result.Winner:
		return b.Deposit - a.result.Price, nil
	}
	return b.Deposit, nil
}

// Cancel is allowed to the seller while nobody has committed yet.
func (a *Auction) Cancel(now time.Time, caller address) error {
	if caller != a.Seller {
		return ErrNotSeller
	}
	if a.Phase(now) != PhaseCommit {
		return ErrWrongPhase
	}
	if a.bids.Size() > 0 {
		return ErrHasBids
	}
	a.cancelled = true
	return nil
}

// Read-only accessors.

func (a *Auction) BidCount() int      { return a.bids.Size() }
func (a *Auction) RevealedCount() int { return a.revealed }
func (a *Auction) PenaltyPool() int64 { return a.penaltyPool }
func (a *Auction) Result() Result     { return a.result }
func (a *Auction) Settled() bool      { return a.settled }

// Leading returns the current best revealed bid (only meaningful in reveal).
func (a *Auction) Leading() (address, int64, bool) {
	if a.winner == nil {
		return "", 0, false
	}
	return a.winner.Bidder, a.winner.Amount, true
}

func (a *Auction) GetBid(bidder address) (Bid, bool) {
	b := a.getBid(bidder)
	if b == nil {
		return Bid{}, false
	}
	return *b, true
}

// IterateBids walks bids in commit order. Bounded by MaxBidders.
func (a *Auction) IterateBids(fn func(b Bid) bool) {
	list := make([]*Bid, a.seq+1)
	a.bids.Iterate("", "", func(_ string, v any) bool {
		b := v.(*Bid)
		list[b.Seq] = b
		return false
	})
	for _, b := range list {
		if b != nil && fn(*b) {
			return
		}
	}
}

func (a *Auction) getBid(bidder address) *Bid {
	v := a.bids.Get(bidder.String())
	if v == nil {
		return nil
	}
	return v.(*Bid)
}

func isHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}
