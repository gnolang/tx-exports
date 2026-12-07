// Package auction is a deposit-backed sealed-bid (Vickrey) auction built on
// sealwax.
//
//   - Bidding: send a deposit in ugnot together with a sealed bid. The
//     deposit must cover your bid; deposits are public, so over-collateralize
//     if you want to hide your bid's size.
//   - Reveal: open your bid. A bid above your deposit cannot be opened.
//   - Settle (anyone): the highest opened bid >= reserve wins and pays the
//     second-highest opened bid (or the reserve, whichever is higher).
//     Ties go to the earliest seal.
//   - Claim: everyone withdraws what they are owed (pull payments). Opened
//     losing bids get their whole deposit back, the winner gets
//     deposit - price back, the seller receives the price.
//   - Seals that are never opened forfeit their deposit, which is burned
//     (locked in this realm forever). Nobody profits from an unopened seal:
//     paying forfeits to the seller would let a seller place a free "ladder"
//     of shill bids from other addresses and open only the rung just below
//     the best honest bid; burning makes every unopened rung cost its deposit.
package auction

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	Denom         = "ugnot"
	MaxTitleLen   = 80
	MaxDescLen    = 400
	MaxWindow     = 200_000 // blocks per phase
	MaxBidders    = 100
	MinDeposit    = 100_000 // 0.1 GNOT floor per bid, makes filling all seats costly
	MaxAmount     = 1_000_000_000_000_000 // 1e9 GNOT, keeps every sum far from int64 overflow
	maxBidDigits  = 16
	settleEventTy = "AuctionSettled"
)

type auction struct {
	id            int
	seller        address
	title         string
	desc          string
	reserve       int64
	minDeposit    int64
	round         *sealwax.Round
	deposits      avl.Tree // address -> int64
	totalDeposits int64
	createdAt     int64

	settled    bool
	winner     address
	winningBid int64
	price      int64
	forfeited  int64
}

var (
	auctions avl.Tree // key(id) -> *auction
	nextID   int

	credits      avl.Tree // address -> int64, claimable ugnot
	totalCredits int64    // sum of credits
	totalLocked  int64    // sum of deposits of unsettled auctions
	totalBurned  int64    // forfeited deposits, never withdrawable
)

// Create lists an item. reserve is the minimum price and minDeposit the
// minimum deposit per bid (both in ugnot, minDeposit >= max(reserve, MinDeposit)).
func Create(cur realm, title, description string, reserve, minDeposit, commitBlocks, revealBlocks int64) int {
	rejectCoins(cur)
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" || len(title) > MaxTitleLen {
		panic("title must be 1-" + strconv.Itoa(MaxTitleLen) + " bytes")
	}
	if len(description) > MaxDescLen {
		panic("description must be at most " + strconv.Itoa(MaxDescLen) + " bytes")
	}
	if reserve < 0 || reserve > MaxAmount {
		panic("invalid reserve")
	}
	if minDeposit < MinDeposit || minDeposit < reserve || minDeposit > MaxAmount {
		panic("minDeposit must be >= max(reserve, " + strconv.FormatInt(MinDeposit, 10) + ")")
	}
	if commitBlocks < 1 || commitBlocks > MaxWindow || revealBlocks < 1 || revealBlocks > MaxWindow {
		panic("phase lengths must be 1-" + strconv.Itoa(MaxWindow) + " blocks")
	}
	nextID++
	id := nextID
	h := height()
	round, err := sealwax.NewRound(0, cur, strconv.Itoa(id), sealwax.Config{
		CommitEnd:   h + commitBlocks,
		RevealEnd:   h + commitBlocks + revealBlocks,
		MaxEntries:  MaxBidders,
		MaxValueLen: maxBidDigits,
	})
	if err != nil {
		panic(err)
	}
	a := &auction{
		id:         id,
		seller:     cur.Previous().Address(),
		title:      title,
		desc:       description,
		reserve:    reserve,
		minDeposit: minDeposit,
		round:      round,
		createdAt:  h,
	}
	auctions.Set(key(id), a)
	chain.Emit("AuctionCreated", "id", strconv.Itoa(id), "round", round.ID(), "seller", string(a.seller))
	return id
}

// Bid places a sealed bid. It must be called directly by a user
// (`gnokey maketx call ... -send <deposit>ugnot`), so that the attached coins
// really arrived at this realm. seal = sha256 hex of
// "sealwax/v1|<round>|<your address>|<len(bid)>|<bid in ugnot>|<salt>".
func Bid(cur realm, id int, seal string) {
	if !cur.Previous().IsUserCall() {
		panic("bids must be sent directly with `gnokey maketx call -send`")
	}
	a := mustAuction(id)
	bidder := cur.Previous().Address()
	if bidder == a.seller {
		panic("the seller cannot bid")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom {
		panic("send exactly one coin denomination: " + Denom)
	}
	amount := sent[0].Amount
	if amount < a.minDeposit || amount > MaxAmount {
		panic("deposit must be between " + strconv.FormatInt(a.minDeposit, 10) + " and " + strconv.FormatInt(MaxAmount, 10) + " " + Denom)
	}
	if err := a.round.Commit(0, cur, seal); err != nil {
		panic(err)
	}
	a.deposits.Set(string(bidder), amount)
	a.totalDeposits += amount
	totalLocked += amount
	chain.Emit("BidSealed", "id", strconv.Itoa(id), "bidder", string(bidder), "deposit", strconv.FormatInt(amount, 10))
}

// Reveal opens the caller's bid (in ugnot). The bid must not exceed the
// deposit; such a seal cannot be opened and its deposit is forfeited.
func Reveal(cur realm, id int, bid int64, salt string) {
	rejectCoins(cur)
	a := mustAuction(id)
	bidder := cur.Previous().Address()
	dep := a.depositOf(bidder)
	if dep == 0 {
		panic(sealwax.ErrNoCommitment)
	}
	if bid < 1 {
		panic("bid must be positive")
	}
	if bid > dep {
		panic("bid exceeds your deposit; this bid cannot be opened")
	}
	if _, err := a.round.Reveal(0, cur, strconv.FormatInt(bid, 10), salt); err != nil {
		panic(err)
	}
	chain.Emit("BidOpened", "id", strconv.Itoa(id), "bidder", string(bidder), "bid", strconv.FormatInt(bid, 10))
}

// Settle computes the outcome once bidding is closed and credits everybody.
// Anyone can call it, exactly once per auction.
func Settle(cur realm, id int) {
	rejectCoins(cur)
	a := mustAuction(id)
	if a.settled {
		panic("already settled")
	}
	if !a.round.IsClosed() {
		panic(sealwax.ErrNotClosed)
	}
	a.settle()
	chain.Emit(settleEventTy, "id", strconv.Itoa(id), "winner", string(a.winner), "price", strconv.FormatInt(a.price, 10))
}

func (a *auction) settle() {
	// Winner: highest opened bid >= reserve; earliest seal wins ties
	// (Opened() is in commit order and we only replace on strictly greater).
	var best, second int64
	var winner address
	for _, e := range a.round.Opened() {
		bid := mustParseBid(e.Value)
		if bid > best {
			second = best
			best = bid
			winner = e.Who
		} else if bid > second {
			second = bid
		}
	}
	if winner != "" && best >= a.reserve {
		a.winner = winner
		a.winningBid = best
		a.price = second
		if a.price < a.reserve {
			a.price = a.reserve
		}
	}
	for _, e := range a.round.Entries() {
		dep := a.depositOf(e.Who)
		switch {
		case !e.Revealed:
			a.forfeited += dep
		case e.Who == a.winner:
			credit(e.Who, dep-a.price)
		default:
			credit(e.Who, dep)
		}
	}
	credit(a.seller, a.price)
	totalBurned += a.forfeited
	totalLocked -= a.totalDeposits
	a.settled = true
}

// Claim withdraws everything the caller is owed, across all auctions.
func Claim(cur realm) {
	rejectCoins(cur)
	who := cur.Previous().Address()
	amt := ClaimableOf(who)
	if amt == 0 {
		panic("nothing to claim")
	}
	credits.Remove(string(who))
	totalCredits -= amt
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin(Denom, amt)))
	chain.Emit("Claimed", "who", string(who), "amount", strconv.FormatInt(amt, 10))
}

// ClaimableOf returns the ugnot that who can withdraw with Claim.
func ClaimableOf(who address) int64 {
	v := credits.Get(string(who))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// Liabilities returns the ugnot this realm owes: deposits locked in open
// auctions and credits waiting to be claimed. The realm balance must always
// be at least locked + claimable.
func Liabilities() (locked, claimable int64) { return totalLocked, totalCredits }

// Burned returns the total of forfeited deposits (held forever, owed to nobody).
func Burned() int64 { return totalBurned }

// rejectCoins refuses coins attached to calls that do not take a deposit, so
// they cannot get stuck in the realm.
func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept coins")
	}
}

// RoundID returns the sealwax round ID of an auction (needed to build a seal).
func RoundID(id int) string { return mustAuction(id).round.ID() }

func credit(who address, amt int64) {
	if amt <= 0 {
		return
	}
	credits.Set(string(who), ClaimableOf(who)+amt)
	totalCredits += amt
}

func (a *auction) depositOf(who address) int64 {
	v := a.deposits.Get(string(who))
	if v == nil {
		return 0
	}
	return v.(int64)
}

func mustParseBid(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 1 {
		panic("corrupt bid") // unreachable: Reveal only accepts positive canonical integers
	}
	return n
}

func mustAuction(id int) *auction {
	v := auctions.Get(key(id))
	if v == nil {
		panic("auction not found")
	}
	return v.(*auction)
}

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 8-len(s)) + s
}
