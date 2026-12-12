// Package countersign is an escrow realm on Gno.land.
//
// Funds lock in the realm until both parties submit a document hash. If the
// two hashes are identical, the seller is paid. If they never match, the
// buyer is refunded after expiry. A refused release records the seller hash
// and the first differing byte on chain.
//
// v2: Release is called by the SELLER, who submits the hash of the document
// they delivered and claims payment on a match. v1 had the buyer submit
// both hashes, so the seller had no agency in the deal; v2 is the escrow
// flow the brief originally described (buyer opens, seller claims,
// buyer refunds after expiry if nothing is delivered).
//
// Four public methods only: Open, Release, Refund, Render.
// Expiry is a block height, never a timestamp.
// Amounts are 6-decimal ugnot; 1 GNOT = 1,000,000 ugnot.
//
// Written against Gno v1.8.1. The v1.8.1 APIs differ from older `std.*`
// spellings: coins sent are read with unsafe.OriginSend, payouts go through
// banker.NewBanker(banker.BankerTypeRealmSend, cur), height comes from
// runtime.ChainHeight, and events use chain.Emit. Caller identity is
// cur.Previous().Address().
package countersign

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// Status is the lifecycle state of a deal.
type Status int

const (
	Awaiting Status = iota
	// Matched means a seller hash was submitted and compared, but the
	// hashes differed, so the release was refused. See Release.
	Matched
	Released
	Refunded
)

func (s Status) String() string {
	switch s {
	case Awaiting:
		return "Awaiting"
	case Matched:
		return "Matched"
	case Released:
		return "Released"
	case Refunded:
		return "Refunded"
	default:
		return "Unknown"
	}
}

// Deal is one escrow. Deals are appended, never deleted.
type Deal struct {
	ID           uint64
	Buyer        address
	Seller       address
	Amount       int64 // ugnot locked in the realm
	BuyerHash    string
	SellerHash   string
	Status       Status
	ExpiryHeight int64
	FirstDiff    int // index of the first differing byte, -1 if none computed
	ReleasedAt   int64
}

var (
	deals  []*Deal
	nextID uint64 = 1
)

// firstDiff returns the index of the first differing byte between a and b,
// or -1 if they are equal. Lengths are compared too: if one string is a
// prefix of the other, the first differing index is the shorter length.
func firstDiff(a, b string) int {
	n := len(a)
	if len(b) < n {
		n = len(b)
	}
	for i := 0; i < n; i++ {
		if a[i] != b[i] {
			return i
		}
	}
	if len(a) != len(b) {
		return n
	}
	return -1
}

// isLowerHex reports whether s contains only lowercase hex characters.
func isLowerHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') {
			continue
		}
		return false
	}
	return true
}

func getDeal(id uint64) *Deal {
	for _, d := range deals {
		if d.ID == id {
			return d
		}
	}
	panic("deal not found")
}

// Open locks funds in the realm for a new deal. The caller is the buyer;
// the sent ugnot is the locked amount. buyerHash must be the 64-character
// lowercase hex digest of the buyer's document.
func Open(cur realm, seller address, buyerHash string, expiryBlocks int64) {
	// Payment verification (v1.8.1): unsafe.OriginSend reports the coins
	// attached to the original transaction, which only equals what this
	// realm received when the caller is a pure EOA (gnokey maketx call).
	// A maketx run ephemeral realm or an intermediate code realm could
	// consume the send envelope first, so reject anything that is not a
	// direct user call.
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if len(buyerHash) != 64 {
		panic("hash must be 64 hex characters")
	}
	if !isLowerHex(buyerHash) {
		panic("hash must be lowercase hex")
	}
	if expiryBlocks < 1 || expiryBlocks > 2_592_000 {
		panic("expiry out of range")
	}
	buyer := cur.Previous().Address()
	if seller == buyer {
		panic("cannot open a deal with yourself")
	}
	amount := unsafe.OriginSend().AmountOf("ugnot")
	if amount <= 0 {
		panic("no funds attached")
	}
	id := nextID
	nextID++
	d := &Deal{
		ID:           id,
		Buyer:        buyer,
		Seller:       seller,
		Amount:       amount,
		BuyerHash:    buyerHash,
		Status:       Awaiting,
		ExpiryHeight: runtime.ChainHeight() + expiryBlocks,
		FirstDiff:    -1,
	}
	deals = append(deals, d)
	chain.Emit("DealOpened",
		"id", strconv.FormatUint(id, 10),
		"buyer", string(buyer),
		"seller", string(seller),
		"amount", strconv.FormatInt(amount, 10))
}

// Release pays the seller if the submitted hash is byte-identical to the
// buyer's hash. The caller must be the seller: the seller submits the hash
// of what they delivered and claims payment on a match. It returns
// "released" on success, or "hashes differ at byte N" on a refusal.
//
// The refusal is a RETURN VALUE, not a panic, by design. The first version
// of this realm recorded the refusal and then panicked; that passed `gno
// test` but was proven wrong on Onyx on 2026-12-10: a panicking MsgCall
// has its whole message phase reverted by the chain's BaseApp cache wrap,
// so the refused release left the deal untouched (still Awaiting, seller
// hash "not submitted"). A transaction that fails cannot record why it
// failed. So a refusal is now an ordinary successful transaction that
// records the seller hash and the first differing byte on the deal, emits
// a ReleaseRefused event, and returns the reason. A refused deal stays
// open: the seller may retry Release with the correct hash, or the buyer
// may refund after expiry.
func Release(cur realm, id uint64, sellerHash string) string {
	d := getDeal(id)
	caller := cur.Previous().Address()
	if caller != d.Seller {
		panic("only the seller can release")
	}
	if d.Status == Released || d.Status == Refunded {
		panic("deal is already closed")
	}
	if len(sellerHash) != 64 || !isLowerHex(sellerHash) {
		panic("hash must be 64 hex characters")
	}
	diff := firstDiff(d.BuyerHash, sellerHash)
	if diff != -1 {
		// Record the refusal and return the reason. The transaction
		// succeeds, so the record persists on chain.
		d.SellerHash = sellerHash
		d.FirstDiff = diff
		d.Status = Matched
		chain.Emit("ReleaseRefused",
			"id", strconv.FormatUint(id, 10),
			"byte", strconv.Itoa(diff))
		return "hashes differ at byte " + strconv.Itoa(diff)
	}
	d.SellerHash = sellerHash
	d.Status = Released
	d.ReleasedAt = runtime.ChainHeight()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), d.Seller, chain.NewCoins(chain.NewCoin("ugnot", d.Amount)))
	chain.Emit("DealReleased",
		"id", strconv.FormatUint(id, 10),
		"seller", string(d.Seller),
		"amount", strconv.FormatInt(d.Amount, 10),
		"height", strconv.FormatInt(d.ReleasedAt, 10))
	return "released"
}

// Refund returns the locked funds to the buyer after expiry. The caller
// must be the buyer, the deal must not already be released or refunded,
// and the current block height must be past the deal's expiry height.
func Refund(cur realm, id uint64) {
	d := getDeal(id)
	caller := cur.Previous().Address()
	if caller != d.Buyer {
		panic("only the buyer can refund")
	}
	if d.Status == Released || d.Status == Refunded {
		panic("deal is already closed")
	}
	if runtime.ChainHeight() <= d.ExpiryHeight {
		panic("expiry has not passed")
	}
	d.Status = Refunded
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), d.Buyer, chain.NewCoins(chain.NewCoin("ugnot", d.Amount)))
	chain.Emit("DealRefunded",
		"id", strconv.FormatUint(id, 10),
		"buyer", string(d.Buyer),
		"amount", strconv.FormatInt(d.Amount, 10))
}
