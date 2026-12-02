// Package house is Hushbid's auction house: sealed-bid (commit-reveal)
// auctions for GRC721 NFTs, paid in GNOT.
//
// The realm escrows the NFT and every bidder's deposit. The auction rules
// themselves live in gno.land/p/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/sealedauction/v1 so other realms can
// reuse them.
//
// Any GRC721 collection can be auctioned once its realm registers it:
//
//	house.RegisterCollection(cross(cur), Token)
//
// Selling (seller):
//  1. approve this realm's address on the NFT in its collection realm
//  2. CreateAuction(collection, tokenID, reserve, commitMinutes, revealMinutes, vickrey, standardDeposits)
//
// Bidding (bidder), using the web helper to build the hash:
//  1. Commit(auctionID, hash) with -send <deposit>ugnot, deposit >= bid
//  2. Reveal(auctionID, bid, salt) during the reveal window
//  3. after Settle, Claim(auctionID) to pull back the refund
package house

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/sealedauction/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom            = "ugnot"
	MaxBidders       = 50
	MinPhaseMinutes  = 1
	MaxPhaseMinutes  = 7 * 24 * 60
	DefaultPageItems = 20
)

type Lot struct {
	Auction    *sealedauction.Auction
	Collection string // registry key: <realm path>.<symbol>
	TokenID    grc721.TokenID
	Created    time.Time
}

var (
	selfAddr    address
	selfPath    string   // e.g. /r/hushbid/house, for gnoweb links
	collections avl.Tree // key -> *grc721.Token
	lots        avl.Tree // padded id -> *Lot
	lotCount    int
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// RegisterCollection lets an NFT realm list its collection. It must be
// called by the realm that created the token, so nobody can register a
// collection on someone else's behalf.
func RegisterCollection(cur realm, tok *grc721.Token) string {
	if tok == nil {
		panic("nil token")
	}
	rlmPath := cur.Previous().PkgPath()
	if rlmPath == "" {
		panic("only a realm can register its collection")
	}
	key := rlmPath + "." + tok.GetSymbol()
	if !strings.HasPrefix(tok.ID(), key+".") {
		panic("token must be registered from its own realm")
	}
	if collections.Has(key) {
		panic("collection already registered")
	}
	collections.Set(key, tok)
	chain.Emit("CollectionRegistered", "collection", key)
	return key
}

// CreateAuction escrows the NFT and opens the commit phase.
// The seller must first approve this realm's address for tokenID.
//
// standardDeposits makes bidders pick a deposit from
// sealedauction.StandardTiers (1, 2, 5, 10, 20, 50... GNOT), so deposits
// only reveal a band, never the bid.
func CreateAuction(cur realm, collection string, tokenID string, reserve int64, commitMinutes, revealMinutes int, vickrey, standardDeposits bool) string {
	seller := cur.Previous().Address()
	tok := mustCollection(collection)
	tid := grc721.TokenID(tokenID)

	owner, err := tok.OwnerOf(tid)
	checkErr(err)
	if owner != seller {
		panic("caller does not own this NFT")
	}
	checkMinutes(commitMinutes)
	checkMinutes(revealMinutes)

	now := time.Now()
	commitEnd := now.Add(time.Duration(commitMinutes) * time.Minute)
	revealEnd := commitEnd.Add(time.Duration(revealMinutes) * time.Minute)

	lotCount++
	id := strconv.Itoa(lotCount)
	a, err := sealedauction.New(id, seller, reserve, commitEnd, revealEnd, vickrey, MaxBidders)
	checkErr(err)
	a.StandardDeposits = standardDeposits

	// Pull the NFT into escrow. Fails unless the seller approved us.
	if err := tok.RealmTeller(0, cur).TransferFrom(0, cur, seller, cur.Address(), tid); err != nil {
		panic("cannot escrow NFT (did you approve " + cur.Address().String() + "?): " + err.Error())
	}

	lots.Set(lotKey(id), &Lot{Auction: a, Collection: collection, TokenID: tid, Created: now})
	chain.Emit("AuctionCreated", "id", id, "collection", collection, "token", tokenID, "seller", seller.String())
	return id
}

// Commit places a sealed bid. Attach the deposit with -send; it must be
// at least your real bid. Deposit more than you bid to hide your bid.
func Commit(cur realm, auctionID string, hash string) {
	// OriginSend only describes coins that really reached this realm when
	// the caller is an EOA doing a direct call.
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can commit")
	}
	bidder := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("send the deposit in " + Denom + " only")
	}
	lot := mustLot(auctionID)
	checkErr(lot.Auction.Commit(time.Now(), bidder, hash, sent[0].Amount))
	chain.Emit("BidCommitted", "id", auctionID, "bidder", bidder.String(), "deposit", strconv.FormatInt(sent[0].Amount, 10))
}

// Reveal opens your bid. bid is in ugnot; salt is the one used for Commit.
func Reveal(cur realm, auctionID string, bid int64, salt string) {
	bidder := cur.Previous().Address()
	lot := mustLot(auctionID)
	checkErr(lot.Auction.Reveal(time.Now(), bidder, bid, salt))
	chain.Emit("BidRevealed", "id", auctionID, "bidder", bidder.String(), "bid", strconv.FormatInt(bid, 10))
}

// Settle can be called by anyone once the reveal window closed. The NFT
// goes to the winner (or back to the seller) and the seller is paid.
func Settle(cur realm, auctionID string) {
	lot := mustLot(auctionID)
	r, err := lot.Auction.Settle(time.Now())
	checkErr(err)

	to := lot.Auction.Seller
	if r.HasWinner {
		to = r.Winner
	}
	tok := mustCollection(lot.Collection)
	checkErr(tok.RealmTeller(0, cur).TransferFrom(0, cur, cur.Address(), to, lot.TokenID))
	pay(cur, lot.Auction.Seller, r.SellerProceeds)

	chain.Emit("AuctionSettled", "id", auctionID, "winner", r.Winner.String(), "price", strconv.FormatInt(r.Price, 10))
}

// Claim pays back your deposit after settlement: minus the price if you
// won, minus the 10% penalty if you never revealed.
func Claim(cur realm, auctionID string) {
	bidder := cur.Previous().Address()
	lot := mustLot(auctionID)
	amount, err := lot.Auction.Claim(bidder)
	checkErr(err)
	pay(cur, bidder, amount)
	chain.Emit("RefundClaimed", "id", auctionID, "bidder", bidder.String(), "amount", strconv.FormatInt(amount, 10))
}

// Cancel returns the NFT to the seller while nobody has bid yet.
func Cancel(cur realm, auctionID string) {
	caller := cur.Previous().Address()
	lot := mustLot(auctionID)
	checkErr(lot.Auction.Cancel(time.Now(), caller))
	tok := mustCollection(lot.Collection)
	checkErr(tok.RealmTeller(0, cur).TransferFrom(0, cur, cur.Address(), lot.Auction.Seller, lot.TokenID))
	chain.Emit("AuctionCancelled", "id", auctionID)
}

// HashFor is a convenience for tests and scripts. Do NOT call it against
// a public node for a real bid: the query would reveal your bid to that
// node. The web helper computes the same hash locally.
func HashFor(auctionID string, bid int64, salt string, bidder address) string {
	return sealedauction.CommitHash(auctionID, bid, salt, bidder)
}

// Address is where sellers send their NFT approval.
func Address() address { return selfAddr }

// Path is this realm's gnoweb path, e.g. /r/hushbid/house.
func Path() string { return selfPath }

func GetLot(auctionID string) *Lot {
	v := lots.Get(lotKey(auctionID))
	if v == nil {
		return nil
	}
	return v.(*Lot)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(Denom, amount)})
}

func mustLot(id string) *Lot {
	lot := GetLot(id)
	if lot == nil {
		panic("unknown auction " + id)
	}
	return lot
}

func mustCollection(key string) *grc721.Token {
	v := collections.Get(key)
	if v == nil {
		panic("unknown collection " + key)
	}
	return v.(*grc721.Token)
}

func checkMinutes(m int) {
	if m < MinPhaseMinutes || m > MaxPhaseMinutes {
		panic(ufmt.Sprintf("phase length must be %d..%d minutes", MinPhaseMinutes, MaxPhaseMinutes))
	}
}

// lotKey zero-pads ids so the avl tree iterates them in numeric order.
func lotKey(id string) string {
	for len(id) < 10 {
		id = "0" + id
	}
	return id
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
