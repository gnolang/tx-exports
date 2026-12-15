// Package blindbid implements sealed-bid second-price (Vickrey) auctions
// settled in native coin (ugnot) on Gno.land.
//
// How it works:
//
//  1. A seller creates an auction with a reserve price, a fixed bid
//     deposit, a commit window and a reveal window. The deposit is also
//     the maximum bid: every bid is fully collateralised by its deposit,
//     so settlement can never fail for non-payment.
//  2. During the commit window each bidder escrows exactly the deposit
//     and posts a commitment:
//     sha256("<bidderAddress>:<amountUgnot>:<salt>") as lowercase hex.
//     Bid amounts stay hidden; nobody can react to anyone else's bid.
//  3. During the reveal window bidders open their commitments. A reveal
//     that does not match the commitment, or that exceeds the deposit
//     cap, is invalid.
//  4. After the reveal window anyone can settle. The highest valid bid
//     at or above the reserve wins and pays the second-highest valid
//     bid, or the reserve if there is no second bid (Vickrey pricing:
//     bidding your true value is the dominant strategy). Ties go to
//     the earliest reveal, and the winner then pays the tied amount.
//  5. Money moves by pull withdrawal. Losing bidders who revealed are
//     credited their full deposit back; the winner is credited the
//     deposit minus the price; the seller is credited the price.
//     Deposits of bidders who never reveal (or reveal invalidly) are
//     forfeited to the seller — this is the standard anti-griefing
//     rule that makes commit-reveal auctions work: without it, a
//     bidder could commit, watch everyone else reveal, and walk away
//     from a losing position for free.
//
// The realm settles payment only. Delivery of the item (a digital good,
// a service, an NFT transfer, ...) is the seller's obligation; the
// settled auction record — winner, price, timestamps — is public and
// permanent, which is what makes non-delivery visible.
package blindbid

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// MaxBidsPerAuction bounds the settle loop so settlement gas stays
// predictable. 256 sealed bids is far beyond a typical sale.
const MaxBidsPerAuction = 256

// MinPhaseSecs is the shortest commit or reveal window. Sealed bidding
// needs windows long enough that a bidder is not forced to reveal in
// the same block they committed.
const MinPhaseSecs = 60

// MaxPhaseSecs caps each phase at 30 days, keeping deadline arithmetic
// far from overflow and auctions from squatting escrow indefinitely.
const MaxPhaseSecs = 30 * 24 * 3600

type Bid struct {
	bidder     address
	commitment string
	revealed   bool
	valid      bool // revealed amount within cap (reserve checked at settle)
	amount     int64
	revealSeq  int // global reveal order, breaks ties
}

type Credit struct {
	to      address
	amount  int64
	claimed bool
}

type Auction struct {
	id          int
	seller      address
	title       string
	description string
	reserve     int64 // ugnot
	deposit     int64 // ugnot; also the maximum bid
	commitEnd   time.Time
	revealEnd   time.Time
	bids        []*Bid
	cancelled   bool
	settled     bool
	hasWinner   bool
	winner      address // meaningful only when hasWinner
	price       int64   // ugnot paid by winner, set at settle
	credits     []*Credit
}

var (
	auctions  avl.Tree // id (decimal string) -> *Auction
	nextID    int
	revealSeq int
)

// ComputeCommitment returns the commitment a bidder must post for a bid.
// It is a pure function: anyone can compute it off-chain with any
// SHA-256 tool over the string "<bidderAddress>:<amountUgnot>:<salt>".
func ComputeCommitment(bidder string, amountUgnot int64, salt string) string {
	sum := sha256.Sum256([]byte(bidder + ":" + strconv.FormatInt(amountUgnot, 10) + ":" + salt))
	return hex.EncodeToString(sum[:])
}

// CreateAuction opens a new sealed-bid auction and returns its ID.
// reserveUgnot is the minimum winning bid; depositUgnot is the fixed
// escrow every bidder posts and also the maximum bid. The commit
// window runs for commitSecs, then the reveal window for revealSecs.
func CreateAuction(cur realm, title, description string, reserveUgnot, depositUgnot, commitSecs, revealSecs int64) int {
	seller := cur.Previous().Address()
	require(strings.TrimSpace(title) != "", "title must not be empty")
	require(len(title) <= 120, "title too long (max 120 chars)")
	require(len(description) <= 2000, "description too long (max 2000 chars)")
	require(reserveUgnot > 0, "reserve must be positive")
	require(depositUgnot >= reserveUgnot, "deposit (max bid) must be at least the reserve")
	require(commitSecs >= MinPhaseSecs && commitSecs <= MaxPhaseSecs, "commit window out of range")
	require(revealSecs >= MinPhaseSecs && revealSecs <= MaxPhaseSecs, "reveal window out of range")

	now := time.Now()
	nextID++
	a := &Auction{
		id:          nextID,
		seller:      seller,
		title:       title,
		description: description,
		reserve:     reserveUgnot,
		deposit:     depositUgnot,
		commitEnd:   now.Add(time.Duration(commitSecs) * time.Second),
		revealEnd:   now.Add(time.Duration(commitSecs+revealSecs) * time.Second),
	}
	auctions.Set(strconv.Itoa(a.id), a)
	return a.id
}

// CommitBid escrows the auction's fixed deposit and records a sealed
// bid commitment. Send exactly depositUgnot with the call
// (-send <deposit>ugnot). One bid per address; the seller cannot bid.
func CommitBid(cur realm, id int, commitment string) {
	// Only a direct user call: OriginSend describes coins that actually
	// landed at this realm only when the caller is a pure EOA. An
	// intermediate realm or maketx-run ephemeral realm could attach
	// -send and spend the envelope elsewhere, leaving a phantom
	// deposit that settlement would pay out of other bidders' escrow.
	require(cur.Previous().IsUserCall(), "only user-call (maketx call) accepted")
	a := mustGet(id)
	bidder := cur.Previous().Address()
	require(!a.cancelled, "auction cancelled")
	require(time.Now().Before(a.commitEnd), "commit window closed")
	require(bidder != a.seller, "seller cannot bid on own auction")
	require(len(a.bids) < MaxBidsPerAuction, "auction full")
	require(isCommitment(commitment), "commitment must be 64 lowercase hex chars (sha256)")
	for _, b := range a.bids {
		require(b.bidder != bidder, "already committed a bid")
	}
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == a.deposit,
		"send exactly the deposit in ugnot")
	a.bids = append(a.bids, &Bid{bidder: bidder, commitment: commitment})
}

// RevealBid opens a previously committed bid during the reveal window.
// The amount must be positive and no more than the deposit cap; a
// reveal above the cap is recorded as invalid and forfeits the deposit
// at settle, exactly like never revealing. Revealing below the reserve
// is valid (deposit refunded) but cannot win.
func RevealBid(cur realm, id int, amountUgnot int64, salt string) {
	a := mustGet(id)
	bidder := cur.Previous().Address()
	now := time.Now()
	require(!a.cancelled, "auction cancelled")
	require(!now.Before(a.commitEnd), "reveal window not open yet")
	require(now.Before(a.revealEnd), "reveal window closed")
	b := a.bidOf(bidder)
	require(b != nil, "no committed bid from this address")
	require(!b.revealed, "bid already revealed")
	require(ComputeCommitment(string(bidder), amountUgnot, salt) == b.commitment,
		"reveal does not match commitment")
	b.revealed = true
	b.amount = amountUgnot
	b.valid = amountUgnot > 0 && amountUgnot <= a.deposit
	revealSeq++
	b.revealSeq = revealSeq
}

// Settle closes an auction after the reveal window and books every
// payout as a withdrawable credit. Anyone may call it; it runs once.
func Settle(cur realm, id int) {
	a := mustGet(id)
	require(!a.cancelled, "auction cancelled")
	require(!a.settled, "already settled")
	require(!time.Now().Before(a.revealEnd), "reveal window still open")
	a.settled = true

	// Find winner (highest valid bid >= reserve, earliest reveal on
	// ties) and the second price.
	var winner *Bid
	var second int64
	for _, b := range a.bids {
		if !b.revealed || !b.valid || b.amount < a.reserve {
			continue
		}
		switch {
		case winner == nil || b.amount > winner.amount:
			if winner != nil && winner.amount > second {
				second = winner.amount
			}
			winner = b
		case b.amount == winner.amount:
			// Tie: earlier reveal keeps the win; price is the tied bid.
			if b.revealSeq < winner.revealSeq {
				winner = b
			}
			second = b.amount
		case b.amount > second:
			second = b.amount
		}
	}

	price := a.reserve
	if second > price {
		price = second
	}

	var forfeited int64
	for _, b := range a.bids {
		switch {
		case winner != nil && b == winner:
			a.credit(b.bidder, a.deposit-price)
		case b.revealed && b.valid:
			a.credit(b.bidder, a.deposit)
		default:
			// Never revealed, or revealed invalidly: deposit forfeited.
			forfeited += a.deposit
		}
	}
	if winner != nil {
		a.hasWinner = true
		a.winner = winner.bidder
		a.price = price
		a.credit(a.seller, price+forfeited)
	} else if forfeited > 0 {
		a.credit(a.seller, forfeited)
	}
}

// CancelAuction cancels an auction that has no bids yet. Seller only.
// Once a single deposit is escrowed the auction must run its course:
// bidders committed against the published rules.
func CancelAuction(cur realm, id int) {
	a := mustGet(id)
	require(cur.Previous().Address() == a.seller, "only the seller can cancel")
	require(!a.cancelled, "auction cancelled")
	require(!a.settled, "already settled")
	require(len(a.bids) == 0, "cannot cancel after bids are committed")
	a.cancelled = true
}

// Withdraw pays out the caller's settled credit for one auction.
func Withdraw(cur realm, id int) int64 {
	a := mustGet(id)
	require(a.settled, "auction not settled yet")
	caller := cur.Previous().Address()
	var total int64
	for _, c := range a.credits {
		if c.to == caller && !c.claimed {
			c.claimed = true
			total += c.amount
		}
	}
	require(total > 0, "no withdrawable credit for this address")
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), caller, chain.Coins{chain.NewCoin("ugnot", total)})
	return total
}

// CreditOf reports the unclaimed settled credit of an address.
func CreditOf(id int, who address) int64 {
	a := auctions.Get(strconv.Itoa(id))
	if a == nil {
		return 0
	}
	var total int64
	for _, c := range a.(*Auction).credits {
		if c.to == who && !c.claimed {
			total += c.amount
		}
	}
	return total
}

// Phase returns the auction's current phase:
// cancelled, commit, reveal, settleable, or settled.
func (a *Auction) Phase() string {
	now := time.Now()
	switch {
	case a.cancelled:
		return "cancelled"
	case a.settled:
		return "settled"
	case now.Before(a.commitEnd):
		return "commit"
	case now.Before(a.revealEnd):
		return "reveal"
	default:
		return "settleable"
	}
}

func (a *Auction) bidOf(who address) *Bid {
	for _, b := range a.bids {
		if b.bidder == who {
			return b
		}
	}
	return nil
}

func (a *Auction) credit(to address, amount int64) {
	if amount <= 0 {
		return
	}
	a.credits = append(a.credits, &Credit{to: to, amount: amount})
}

func mustGet(id int) *Auction {
	v := auctions.Get(strconv.Itoa(id))
	require(v != nil, "unknown auction ID")
	return v.(*Auction)
}

func isCommitment(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func require(check bool, msg string) {
	if !check {
		panic(msg)
	}
}

// Render lists auctions, or shows one auction when path is its ID.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	v := auctions.Get(path)
	if v == nil {
		return "# BlindBid\n\n404: unknown auction `" + path + "`\n\n[All auctions](:)\n"
	}
	return v.(*Auction).renderDetail()
}

// sanitize strips markdown link/image syntax from seller-supplied text
// so an auction title cannot inject links into the rendered page.
func sanitize(s string) string {
	r := strings.NewReplacer("[", "(", "]", ")", "<", "(", ">", ")", "`", "'")
	return r.Replace(s)
}

func renderHome() string {
	out := "# BlindBid — sealed-bid second-price auctions\n\n"
	out += "Bid in secret, pay the second price. Bids are committed as hashes " +
		"with a fully-collateralising deposit, revealed after the commit window, " +
		"and settled at the second-highest bid (Vickrey). Unrevealed deposits " +
		"are forfeited to the seller.\n\n"
	if auctions.Size() == 0 {
		out += "_No auctions yet. Create the first one with `CreateAuction`._\n"
		return out + howTo()
	}
	out += "## Auctions\n\n"
	size := auctions.Size()
	auctions.ReverseIterateByOffset(size-20, 20, func(key string, value any) bool {
		a := value.(*Auction)
		out += ufmt.Sprintf("- [#%d %s](:%s) — %s, %d bid(s), reserve %dugnot, deposit/max bid %dugnot\n",
			a.id, sanitize(a.title), key, a.Phase(), len(a.bids), a.reserve, a.deposit)
		return false
	})
	return out + howTo()
}

func (a *Auction) renderDetail() string {
	out := ufmt.Sprintf("# #%d %s\n\n", a.id, sanitize(a.title))
	if a.description != "" {
		out += sanitize(a.description) + "\n\n"
	}
	out += ufmt.Sprintf("- phase: **%s**\n", a.Phase())
	out += ufmt.Sprintf("- seller: `%s`\n", a.seller)
	out += ufmt.Sprintf("- reserve: %dugnot\n", a.reserve)
	out += ufmt.Sprintf("- deposit / max bid: %dugnot\n", a.deposit)
	out += ufmt.Sprintf("- commit until: %s\n", a.commitEnd.Format(time.RFC3339))
	out += ufmt.Sprintf("- reveal until: %s\n", a.revealEnd.Format(time.RFC3339))
	out += ufmt.Sprintf("- bids committed: %d\n", len(a.bids))
	if a.settled {
		if a.hasWinner {
			out += ufmt.Sprintf("- winner: `%s`\n- price paid (second price): %dugnot\n", a.winner, a.price)
		} else {
			out += "- winner: none (reserve not met)\n"
		}
	}
	if len(a.bids) > 0 {
		out += "\n## Bids\n\n"
		for _, b := range a.bids {
			switch {
			case b.revealed && b.valid:
				out += ufmt.Sprintf("- `%s` revealed %dugnot\n", b.bidder, b.amount)
			case b.revealed:
				out += ufmt.Sprintf("- `%s` revealed invalidly (deposit forfeited)\n", b.bidder)
			default:
				out += ufmt.Sprintf("- `%s` committed `%s…`\n", b.bidder, b.commitment[:16])
			}
		}
	}
	out += "\n[All auctions](:)\n"
	return out
}

func howTo() string {
	return "\n## How to bid\n\n" +
		"1. Pick an amount (at most the deposit) and a secret salt.\n" +
		"2. Commitment = lowercase hex SHA-256 of `<yourAddress>:<amountUgnot>:<salt>`.\n" +
		"3. `CommitBid(id, commitment)` sending exactly the deposit.\n" +
		"4. In the reveal window: `RevealBid(id, amountUgnot, salt)`.\n" +
		"5. After settlement: `Withdraw(id)` collects your credit.\n"
}
