// Realm offers lets anybody make an offer for an application, for sale or not. The buyer's coins wait here, and the buyer can take
// them back at any time until the owner accepts. Accepting pays the owner and hands over the application in one transaction.
//
// It works for every application that keeps its ownership in r/deeds. To accept, the owner consigns the deed to this
// realm, see [Address], and calls [Accept]. A wallet can send both, and before them the end of a listing elsewhere, as one transaction.
//
// # What an offer says
//
// The coins, the least free treasury the buyer accepts, the document that says what is included, and a height at which the
// offer ends. It is for the ownership it was made under: if the application changes hands first, nobody can accept it.
//
// # What is verified when an offer is accepted, and what is not
//
// VERIFIED: the caller owns the deed, the deed is consigned to this realm, the offer is open and unchanged, the application's
// ugnot less what it REPORTS owing is at least the buyer's minimum, the owner agreed to the same amount and document, and
// the buyer owns the deed after.
//
// NOT VERIFIED: that the application obeys its deed, that it cannot be replaced (`private = true`), its other tokens, and its settings. Unlike an
// application that is listed on a marketplace, one that receives an offer is not locked: until the owner accepts, they can use it as before. So the buyer
// should ask for the treasury they expect, and count on nothing above it.
//
// # Coins
//
// What waits for buyers is counted in [Escrow], apart from fees. This realm can send it only to the buyer who paid it in, or, when
// an offer is accepted, to the owner less the fee of 2.5%. The fee is a constant. The fee recipient has no other power.
//
// The network keeps a storage deposit for what an offer stores, and gives a part of it back to whoever closes the offer, not to whoever
// made it. That is apart from the coins of the offer, which go back in full.
//
// An offer proves nothing about what an application is worth: an owner can make one to themselves from another account.
package offers

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/feeledger"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	Denom = "ugnot"

	// FeeBps is taken from the owner's proceeds when they accept: 2.5%, as on the marketplace. Nobody can change it.
	FeeBps = int64(250)

	MinAmount = int64(1_000_000)
	MaxAmount = int64(1_000_000_000_000_000)

	// MaxBlocks is the longest that an offer can stand.
	MaxBlocks = int64(2_000_000)

	MaxURILen   = 300
	PageLimit   = 100
	RenderLimit = 30
)

// States of an offer.
const (
	StateOpen      = "open"
	StateAccepted  = "accepted"
	StateWithdrawn = "withdrawn" // by the buyer
	StateDeclined  = "declined"  // by the owner
	StateReturned  = "returned"  // after its end
	StateEnded     = "ended"     // its height has come, or the owner has changed; the coins still wait
)

type offer struct {
	id             int64
	path           string
	buyer          address
	amount         int64
	minNet         int64
	docURI, docSHA string // what the buyer expects to be included, or both ""
	epoch          int64
	until          int64
	state          string  // stored; ended is derived
	owner          address // who accepted or declined
	made, closed   int64
}

var (
	self address

	feeRecipient, nextFeeRecipient address

	offers = bptree.NewBPTreeN(8) // id -> *offer; closed ones stay
	byApp  = bptree.NewBPTreeN(8) // path, amount and id -> id, for those that hold coins
	byWho  = bptree.NewBPTreeN(8) // buyer and path -> id, for those that hold coins
	ledger = feeledger.MustNew(FeeBps)

	escrow, accepted, volume int64
)

func init(cur realm) {
	self = cur.Address()
	feeRecipient = unsafe.OriginCaller()
}

// --- buyers ---

// Make offers the attached coins for the application at path, for the next blocks blocks. epoch is that of the deed the buyer looked at: if the application
// has changed hands since, nothing is offered. The offer can be accepted only while the application's free
// treasury is at least minNet ugnot; negative accepts one that owes more than it holds. docURI and docSHA are the address and SHA-256 of the document that says
// what is included, or both empty. One open offer per buyer and application: withdraw it to change it. Direct wallet calls only.
// Returns the offer's id.
func Make(cur realm, path string, epoch, minNet int64, docURI, docSHA string, blocks int64) int64 {
	buyer, amount := coinio.Receive(0, cur, Denom)
	if amount < MinAmount || amount > MaxAmount {
		panic("an offer is " + itoa(MinAmount) + ".." + itoa(MaxAmount) + Denom)
	}
	if deeds.Owner(path) == buyer {
		panic("you own this application")
	}
	if deeds.Epoch(path) != epoch {
		panic("the application has changed hands: look at it again")
	}
	if blocks < 1 || blocks > MaxBlocks {
		panic("an offer stands for 1.." + itoa(MaxBlocks) + " blocks")
	}
	if docURI != "" || docSHA != "" {
		assertDocument(docURI, docSHA)
	}
	if old, ok := byWho.Get(whoKey(buyer, path)).(int64); ok {
		panic("you have an offer for this application already: number " + itoa(old))
	}
	now := runtime.ChainHeight()
	o := &offer{
		id: Count(), path: path, buyer: buyer, amount: amount, minNet: minNet, docURI: docURI, docSHA: docSHA,
		epoch: epoch, until: now + blocks, state: StateOpen, made: now,
	}
	offers.Set(pad(o.id), o)
	byApp.Set(o.appKey(), o.id)
	byWho.Set(whoKey(buyer, path), o.id)
	escrow += amount
	chain.Emit("OfferMade", "id", itoa(o.id), "path", path, "buyer", buyer.String(), "amount", itoa(amount), "minNet", itoa(minNet), "until", itoa(o.until))
	return o.id
}

// Withdraw takes the caller's offer back and returns the coins. Buyer only, at any time before it is accepted.
func Withdraw(cur realm, id int64) {
	o := mustHold(id)
	if cur.Previous().Address() != o.buyer {
		panic("only the buyer can withdraw an offer")
	}
	refund(cur, o, StateWithdrawn)
}

// Return sends the coins of an offer that has ended back to its buyer. Anyone may call it.
func Return(cur realm, id int64) {
	o := mustHold(id)
	if o.stateNow() != StateEnded {
		panic("the offer still stands")
	}
	refund(cur, o, StateReturned)
}

// --- owners ---

// Accept sells the application to the buyer of offer id. First consign the deed to [Address] with deeds.Consign, best in the same
// transaction. amount and docSHA are what the owner read in the offer. Pays the owner the amount less the fee. Owner only.
func Accept(cur realm, id, amount int64, docSHA string) {
	o := mustHold(id)
	owner := cur.Previous().Address()
	if deeds.Owner(o.path) != owner {
		panic("only the deed's owner can accept")
	}
	if o.stateNow() != StateOpen {
		panic("the offer has ended")
	}
	if o.amount != amount || o.docSHA != docSHA {
		panic("the offer is not the one accepted")
	}
	if agent, _, _, live := deeds.Consignment(o.path); !live || agent != self {
		panic("consign the deed to " + self.String() + " first")
	}
	if net := Net(o.path); net < o.minNet {
		panic("the free treasury is " + itoa(net) + Denom + ", less than the minimum asked")
	}

	o.owner = owner
	o.close(StateAccepted)
	_, fee := ledger.MustDeposit(owner.String(), o.amount, FeeBps)
	pay, err := ledger.WithdrawAll(owner.String())
	if err != nil {
		panic(err)
	}
	accepted++
	volume += o.amount
	deeds.Convey(cross(cur), o.path, o.buyer)
	if deeds.Owner(o.path) != o.buyer {
		panic("the deed did not reach the buyer")
	}
	coinio.Payout(0, cur, owner, Denom, pay)
	chain.Emit("OfferAccepted", "id", itoa(id), "path", o.path, "owner", owner.String(), "buyer", o.buyer.String(),
		"amount", itoa(o.amount), "paid", itoa(pay), "fee", itoa(fee))
}

// Decline refuses an offer and returns the coins to its buyer. Owner of the application only.
func Decline(cur realm, id int64) {
	o := mustHold(id)
	owner := cur.Previous().Address()
	if deeds.Owner(o.path) != owner {
		panic("only the deed's owner can decline")
	}
	o.owner = owner
	refund(cur, o, StateDeclined)
}

// Unlock releases a deed that was consigned here without an offer being accepted. Owner only.
func Unlock(cur realm, path string) {
	if deeds.Owner(path) != cur.Previous().Address() {
		panic("only the deed's owner may unlock")
	}
	deeds.Release(cross(cur), path)
}

// --- fees ---

// NominateFeeRecipient begins to hand over the right to receive fees. AcceptFeeRecipient completes it.
func NominateFeeRecipient(cur realm, to address) {
	if cur.Previous().Address() != feeRecipient {
		panic("fee recipient only")
	}
	if !to.IsValid() || string(to) != strings.ToLower(string(to)) || to == self {
		panic("address must be valid, lowercase, and not this realm")
	}
	nextFeeRecipient = to
	chain.Emit("FeeRecipientNominated", "to", to.String())
}

func AcceptFeeRecipient(cur realm) {
	who := cur.Previous().Address()
	if nextFeeRecipient == "" || who != nextFeeRecipient {
		panic("caller is not the nominee")
	}
	feeRecipient, nextFeeRecipient = who, ""
	chain.Emit("FeeRecipientChanged", "to", who.String())
}

// WithdrawFees pays the accrued fees to the fee recipient. Anyone may call it.
func WithdrawFees(cur realm) {
	amount := ledger.WithdrawFees()
	if amount == 0 {
		panic("no fees accrued")
	}
	coinio.Payout(0, cur, feeRecipient, Denom, amount)
	chain.Emit("FeesWithdrawn", "to", feeRecipient.String(), "amount", itoa(amount))
}

// --- views ---

// Address is the agent to name in deeds.Consign.
func Address() address { return self }

// Net is the application's ugnot balance less what it reports owing in deeds.
func Net(path string) int64 {
	return coinio.HeldAt(chain.PackageAddress(path), Denom) - deeds.Owed(path)
}

func Count() int64          { return int64(offers.Size()) }
func Accepted() int64       { return accepted }
func Volume() int64         { return volume }
func Escrow() int64         { return escrow }
func FeesAccrued() int64    { return ledger.FeesAccrued() }
func FeeRecipient() address { return feeRecipient }
func Held() int64           { return coinio.HeldAt(self, Denom) }

// State returns the state of an offer.
func State(id int64) string { return must(id).stateNow() }

// For returns at most limit offers for the application that hold coins, up to [PageLimit], the highest amount first, after skipping offset:
// one JSON object per line, see [JSON]. Some may have ended.
func For(path string, offset, limit int) string { return list(byApp, path+" ", offset, limit) }

// By returns at most limit offers by buyer that hold coins, in the same way, in no useful order.
func By(buyer address, offset, limit int) string {
	return list(byWho, buyer.String()+" ", offset, limit)
}

// JSON returns one offer as a JSON object.
func JSON(id int64) string {
	o := must(id)
	return `{"id":` + itoa(o.id) + `,"path":"` + o.path + `","buyer":"` + o.buyer.String() + `","amount":` + itoa(o.amount) +
		`,"minNet":` + itoa(o.minNet) + `,"docURI":"` + o.docURI + `","docSHA":"` + o.docSHA + `","epoch":` + itoa(o.epoch) +
		`,"until":` + itoa(o.until) + `,"state":"` + o.stateNow() + `","owner":"` + o.owner.String() + `","made":` + itoa(o.made) +
		`,"closed":` + itoa(o.closed) + `,"net":` + itoa(Net(o.path)) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// Render shows totals, or the offers for the application if path is its path.
func Render(path string) string {
	if path == "" {
		return "# Offers\n\nOffers for applications, for sale or not. The coins wait here until the owner accepts or the buyer takes them back.\n\n- offers made: " + itoa(Count()) +
			"\n- accepted: " + itoa(accepted) + ", for " + itoa(volume) + Denom + "\n- waiting for buyers: " + itoa(escrow) + Denom + "\n- fee: 2.5% of an accepted offer\n"
	}
	if !deeds.Has(path) {
		return "no deed for this path\n"
	}
	out := "# Offers for " + sanitize.InlineText(path) + "\n\nAn offer does not prove what an application is worth.\n\n| offer | amount | least treasury | buyer | state |\n|---|---|---|---|---|\n"
	each(byApp, path+" ", 0, RenderLimit, func(o *offer) {
		out += "| " + itoa(o.id) + " | " + itoa(o.amount) + Denom + " | " + itoa(o.minNet) + Denom + " | " + o.buyer.String() + " | " + o.stateNow() + " |\n"
	})
	return out
}

// --- internals ---

// stateNow is the only definition of "open": the height has not come, and the owner is of the same epoch as when the offer was made.
func (o *offer) stateNow() string {
	if o.state == StateOpen && (runtime.ChainHeight() >= o.until || deeds.Epoch(o.path) != o.epoch) {
		return StateEnded
	}
	return o.state
}

// close takes the offer out of the books. It must be followed by a payment of its amount.
func (o *offer) close(state string) {
	o.state, o.closed = state, runtime.ChainHeight()
	byApp.Remove(o.appKey())
	byWho.Remove(whoKey(o.buyer, o.path))
	escrow -= o.amount
}

func refund(cur realm, o *offer, state string) {
	o.close(state)
	coinio.Payout(0, cur, o.buyer, Denom, o.amount)
	chain.Emit("OfferClosed", "id", itoa(o.id), "path", o.path, "how", state, "buyer", o.buyer.String(), "amount", itoa(o.amount))
}

func must(id int64) *offer {
	if id < 0 || id >= Count() {
		panic("unknown offer")
	}
	return offers.Get(pad(id)).(*offer)
}

// mustHold returns an offer that still holds its buyer's coins.
func mustHold(id int64) *offer {
	o := must(id)
	if o.state != StateOpen {
		panic("the offer is " + o.state)
	}
	return o
}

// Paths and addresses have no space, so no key is the beginning of another one's.
func (o *offer) appKey() string                { return o.path + " " + pad(o.amount) + pad(o.id) }
func whoKey(buyer address, path string) string { return buyer.String() + " " + path }

func list(t *bptree.BPTree, prefix string, offset, limit int) string {
	if offset < 0 || limit < 1 || limit > PageLimit {
		panic("offset must not be negative and limit must be 1.." + strconv.Itoa(PageLimit))
	}
	var out []string
	each(t, prefix, offset, limit, func(o *offer) { out = append(out, JSON(o.id)) })
	return strings.Join(out, "\n")
}

// each calls f with the offers whose keys begin with prefix, from the last to the first.
func each(t *bptree.BPTree, prefix string, offset, limit int, f func(*offer)) {
	t.ReverseIterate(prefix, prefix+"~", func(_ string, v any) bool {
		if offset > 0 {
			offset--
			return false
		}
		f(must(v.(int64)))
		limit--
		return limit == 0
	})
}

func assertDocument(uri, sha string) {
	if len(uri) > MaxURILen || !(strings.HasPrefix(uri, "gno.land/") || strings.HasPrefix(uri, "https://") || strings.HasPrefix(uri, "ipfs://")) {
		panic("document address must be a gno.land/ file, https:// or ipfs://, at most " + strconv.Itoa(MaxURILen) + " bytes")
	}
	for i := 0; i < len(uri); i++ {
		if c := uri[i]; c <= ' ' || c > '~' || strings.IndexByte("\"'<>()[]\\`|", c) >= 0 {
			panic("document address contains a character that is not allowed")
		}
	}
	if len(sha) != 64 {
		panic("document hash must be 64 lowercase hex characters")
	}
	for i := 0; i < len(sha); i++ {
		if c := sha[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("document hash must be 64 lowercase hex characters")
		}
	}
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
