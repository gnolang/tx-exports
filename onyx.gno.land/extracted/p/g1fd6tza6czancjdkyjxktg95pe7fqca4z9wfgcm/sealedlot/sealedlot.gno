// Package sealedlot implements sealed-bid second-price (Vickrey) auctions.
//
// A seller opens a lot with a reserve price and two windows measured in block
// heights. During the commit window a bidder sends a deposit together with the
// hash of a bid; nobody, the seller included, can read the bid. During the
// reveal window the bidder discloses the amount and the salt, and the House
// checks them against the hash. After the reveal window anyone can settle the
// lot: the highest valid bid at or above the reserve wins, and the winner pays
// the larger of the second-highest valid bid and the reserve.
//
// The House never sends coins. Settlement turns every deposit into credits:
// the price goes to the seller, the rest of the winner's deposit and every
// other deposit go back to their bidders. A realm pays credits out with
// Withdraw. Coins in = credits paid out + credits owed + deposits held.
package sealedlot

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
)

var (
	ErrNoLot          = errors.New("no such lot")
	ErrBadWindows     = errors.New("commit and reveal windows must each be at least one block")
	ErrBadReserve     = errors.New("reserve must be zero or more")
	ErrBadTitle       = errors.New("title must be 1 to 80 characters")
	ErrNotCommitPhase = errors.New("the lot is not taking bids")
	ErrNotRevealPhase = errors.New("the lot is not in its reveal window")
	ErrNotEnded       = errors.New("the reveal window has not ended")
	ErrSettled        = errors.New("the lot is already settled")
	ErrSellerBid      = errors.New("the seller cannot bid on their own lot")
	ErrAlreadyBid     = errors.New("this address already bid on the lot")
	ErrNoDeposit      = errors.New("a bid needs a deposit of at least 1")
	ErrBadHash        = errors.New("the commitment must be 64 hex characters")
	ErrNoBid          = errors.New("this address has no bid on the lot")
	ErrRevealed       = errors.New("the bid is already revealed")
	ErrHashMismatch   = errors.New("amount and salt do not match the commitment")
	ErrOverDeposit    = errors.New("the revealed amount is larger than the deposit")
	ErrBadAmount      = errors.New("the revealed amount must be at least 1")
)

// Phase is where a lot stands at a given block height.
type Phase int

const (
	Commit Phase = iota
	Reveal
	Ended
	Settled
)

func (p Phase) String() string {
	switch p {
	case Commit:
		return "taking sealed bids"
	case Reveal:
		return "revealing bids"
	case Ended:
		return "waiting for settlement"
	}
	return "settled"
}

// Bid is one bidder's entry on a lot.
type Bid struct {
	Bidder   address
	Hash     string
	Deposit  int64
	Revealed bool
	Amount   int64 // valid only when Revealed
}

// Lot is one auction.
type Lot struct {
	ID        int
	Seller    address
	Title     string
	Reserve   int64
	Opened    int64 // height at which the lot was created
	CommitEnd int64 // last height that accepts a bid
	RevealEnd int64 // last height that accepts a reveal
	Bids      []*Bid
	Settled   bool
	Sold      bool
	Winner    address
	Price     int64
}

// PhaseAt returns the lot's phase at height h.
func (l *Lot) PhaseAt(h int64) Phase {
	switch {
	case l.Settled:
		return Settled
	case h <= l.CommitEnd:
		return Commit
	case h <= l.RevealEnd:
		return Reveal
	}
	return Ended
}

func (l *Lot) bidOf(a address) *Bid {
	for _, b := range l.Bids {
		if b.Bidder == a {
			return b
		}
	}
	return nil
}

// Held is the sum of the deposits the lot still holds: all of them until it is
// settled, none after.
func (l *Lot) Held() int64 {
	if l.Settled {
		return 0
	}
	var sum int64
	for _, b := range l.Bids {
		sum += b.Deposit
	}
	return sum
}

// House holds lots and the credits that settlements create.
type House struct {
	lots    []*Lot
	credits map[address]int64
	paid    int64
}

// NewHouse returns an empty House.
func NewHouse() *House {
	return &House{credits: map[address]int64{}}
}

// Lot returns the lot with the given id.
func (hs *House) Lot(id int) (*Lot, error) {
	if id < 1 || id > len(hs.lots) {
		return nil, ErrNoLot
	}
	return hs.lots[id-1], nil
}

// Lots returns every lot, oldest first.
func (hs *House) Lots() []*Lot {
	return hs.lots
}

// Credit returns what addr can withdraw.
func (hs *House) Credit(addr address) int64 {
	return hs.credits[addr]
}

// TotalCredits returns the sum of all credits not yet withdrawn.
func (hs *House) TotalCredits() int64 {
	var sum int64
	for _, c := range hs.credits {
		sum += c
	}
	return sum
}

// TotalHeld returns the sum of the deposits held by unsettled lots.
func (hs *House) TotalHeld() int64 {
	var sum int64
	for _, l := range hs.lots {
		sum += l.Held()
	}
	return sum
}

// TotalPaid returns the sum of all withdrawals.
func (hs *House) TotalPaid() int64 {
	return hs.paid
}

// Open creates a lot at height now. Bids are taken for commitBlocks blocks,
// then reveals for revealBlocks blocks.
func (hs *House) Open(seller address, title string, reserve, now, commitBlocks, revealBlocks int64) (int, error) {
	if len(title) == 0 || len(title) > 80 {
		return 0, ErrBadTitle
	}
	if reserve < 0 {
		return 0, ErrBadReserve
	}
	if commitBlocks < 1 || revealBlocks < 1 || commitBlocks > 1000000 || revealBlocks > 1000000 {
		return 0, ErrBadWindows
	}
	l := &Lot{
		ID:        len(hs.lots) + 1,
		Seller:    seller,
		Title:     title,
		Reserve:   reserve,
		Opened:    now,
		CommitEnd: now + commitBlocks,
		RevealEnd: now + commitBlocks + revealBlocks,
	}
	hs.lots = append(hs.lots, l)
	return l.ID, nil
}

// Commitment returns the hash a bidder commits to: the hex SHA-256 of
// "<lot id>:<bidder address>:<amount>:<salt>".
func Commitment(id int, bidder address, amount int64, salt string) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(id) + ":" + string(bidder) + ":" + strconv.FormatInt(amount, 10) + ":" + salt))
	return hex.EncodeToString(sum[:])
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	_, err := hex.DecodeString(h)
	return err == nil
}

// Bid records a sealed bid with its deposit. The deposit caps the amount the
// bidder can later reveal, so it also tells everyone an upper bound: a bidder
// who wants to hide the amount sends more than the bid.
func (hs *House) Bid(id int, bidder address, hash string, deposit, now int64) error {
	l, err := hs.Lot(id)
	if err != nil {
		return err
	}
	if l.PhaseAt(now) != Commit {
		return ErrNotCommitPhase
	}
	if bidder == l.Seller {
		return ErrSellerBid
	}
	if l.bidOf(bidder) != nil {
		return ErrAlreadyBid
	}
	if deposit < 1 {
		return ErrNoDeposit
	}
	if !validHash(hash) {
		return ErrBadHash
	}
	l.Bids = append(l.Bids, &Bid{Bidder: bidder, Hash: hash, Deposit: deposit})
	return nil
}

// Reveal discloses a bid. A reveal that does not match its commitment, or
// asks for more than the deposit, is refused and the bid stays sealed.
func (hs *House) Reveal(id int, bidder address, amount int64, salt string, now int64) error {
	l, err := hs.Lot(id)
	if err != nil {
		return err
	}
	if l.PhaseAt(now) != Reveal {
		return ErrNotRevealPhase
	}
	b := l.bidOf(bidder)
	if b == nil {
		return ErrNoBid
	}
	if b.Revealed {
		return ErrRevealed
	}
	if amount < 1 {
		return ErrBadAmount
	}
	if Commitment(id, bidder, amount, salt) != b.Hash {
		return ErrHashMismatch
	}
	if amount > b.Deposit {
		return ErrOverDeposit
	}
	b.Revealed = true
	b.Amount = amount
	return nil
}

// Settle closes a lot after its reveal window. The highest revealed bid at or
// above the reserve wins; on a tie the earlier bid wins. The winner pays the
// larger of the reserve and the highest other revealed bid. Every deposit
// becomes credits; bids never revealed are refunded in full.
func (hs *House) Settle(id int, now int64) error {
	l, err := hs.Lot(id)
	if err != nil {
		return err
	}
	if l.Settled {
		return ErrSettled
	}
	if l.PhaseAt(now) != Ended {
		return ErrNotEnded
	}
	var best, second *Bid
	for _, b := range l.Bids {
		if !b.Revealed || b.Amount < l.Reserve {
			continue
		}
		if best == nil || b.Amount > best.Amount {
			second, best = best, b
		} else if second == nil || b.Amount > second.Amount {
			second = b
		}
	}
	l.Settled = true
	if best != nil {
		l.Sold = true
		l.Winner = best.Bidder
		l.Price = l.Reserve
		if second != nil && second.Amount > l.Price {
			l.Price = second.Amount
		}
		hs.credits[l.Seller] += l.Price
	}
	for _, b := range l.Bids {
		refund := b.Deposit
		if l.Sold && b == best {
			refund -= l.Price
		}
		if refund > 0 {
			hs.credits[b.Bidder] += refund
		}
	}
	return nil
}

// Withdraw empties addr's credits and returns the amount the caller must pay out.
func (hs *House) Withdraw(addr address) int64 {
	amount := hs.credits[addr]
	if amount == 0 {
		return 0
	}
	delete(hs.credits, addr)
	hs.paid += amount
	return amount
}
