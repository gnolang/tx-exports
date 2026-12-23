// Realm nile is a marketplace for complete applications. A buyer pays and
// receives control of the application, treasury included, in one transaction.
//
// It sells applications that keep their ownership in r/deeds. The seller
// consigns the deed to this realm, which locks the application, and lists it.
// [Buy] checks the payment, the lock and the treasury, conveys the deed to the
// buyer and credits the seller. If any step fails, nothing happens.
//
// # What Nile verifies, and what it does not
//
// VERIFIED ON CHAIN at the moment of sale: the seller owned the deed, the deed
// was locked without interruption since the listing, the application's ugnot
// balance less what it REPORTS owing is at least the buyer's minimum, and the
// buyer owns the deed after.
//
// NOT VERIFIED BY THIS CODE: that the application obeys its deed, that it has no
// other way to move its funds, that it reports all it owes, and everything off chain (source
// rights, brand, domain, website). A listing's manifest states those; the
// chain stores only its address and SHA-256.
//
// The verifier may attach a transferability class backed by a published report.
// Until then a listing is "unverified". A buyer names the class and the report
// they accept, so nobody buys an unverified application by accident, and a rating
// that changed since the buyer looked stops the purchase.
//
// One thing no contract can see: a realm whose gnomod.toml says `private = true`
// can be replaced by its first deployer at any time, sold or not. Such a realm
// must never be rated fully or partially transferable.
//
// # Independence
//
// Nile never owns an application and an application never imports Nile. A lock
// ends at its height whatever happens here. After a sale Nile has no power over
// the application at all.
//
// # Roles
//
// The fee is a constant. The fee recipient receives fees; the verifier sets
// classes, and by rating a listing non-transferable can stop its sale. Neither
// can touch a listing's price, a lock, or anyone's proceeds.
package nile

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/feeledger"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	Denom = "ugnot"

	// FeeBps is taken from the seller's proceeds on a completed sale: 2.5%.
	// It is a constant; nobody can change it.
	FeeBps = int64(250)

	MinPrice = int64(1_000)
	MaxPrice = int64(1_000_000_000_000_000)

	MaxURILen   = 300
	RenderLimit = 30
)

// Transferability classes.
const (
	ClassUnverified = "unverified"       // no report; the default
	ClassFull       = "fully"            // every declared component transfers
	ClassPartial    = "partially"        // some components stay behind; see the report
	ClassNone       = "non-transferable" // cannot be bought here
)

// Listing states.
const (
	StateActive    = "active"
	StateSold      = "sold"
	StateCancelled = "cancelled"
	StateExpired   = "expired" // the lock ended, or is no longer the listed one
)

type listing struct {
	id          int64
	path        string
	seller      address
	price       int64
	seq         int64 // the consignment this listing was made under
	until       int64 // when that consignment lapses
	manifestURI string
	manifestSHA string
	class       string
	reportURI   string
	reportSHA   string
	state       string // stored: active, sold or cancelled; expired is derived
	buyer       address
	listedAt    int64
	closedAt    int64
}

var (
	self address

	feeRecipient, nextFeeRecipient address
	verifier, nextVerifier         address

	listings = avl.NewTree() // id -> *listing; a slice would make each sale dearer
	current  = avl.NewTree() // application path -> id of its latest listing
	shelf    = avl.NewTree() // id -> true: neither sold, cancelled nor replaced
	ledger   = feeledger.MustNew(FeeBps)

	sales, volume int64
)

func init(cur realm) {
	self = cur.Address()
	feeRecipient = unsafe.OriginCaller()
	verifier = feeRecipient
}

// --- sellers ---

// List offers the application at path for price. First consign its deed to
// [Address] with deeds.Consign. The manifest is a document at manifestURI: best a
// file in a published package that is not private, such as
// gno.land/r/you/app/manifest.gno, which can never change. manifestSHA is its SHA-256 in lowercase hex. A listing cannot be
// edited: cancel it, consign again and list again. Owner only.
func List(cur realm, path string, price int64, manifestURI, manifestSHA string) int64 {
	seller := cur.Previous().Address()
	if deeds.Owner(path) != seller {
		panic("only the deed's owner may list")
	}
	agent, until, seq, live := deeds.Consignment(path)
	if !live || agent != self {
		panic("consign the deed to " + self.String() + " first")
	}
	old := latest(path)
	if old != nil && old.stateNow() == StateActive {
		panic("already listed as " + itoa(old.id))
	}
	if price < MinPrice || price > MaxPrice {
		panic("price must be " + itoa(MinPrice) + ".." + itoa(MaxPrice) + Denom)
	}
	assertDocument(manifestURI, manifestSHA)
	l := &listing{
		id: Count(), path: path, seller: seller, price: price, seq: seq, until: until,
		manifestURI: manifestURI, manifestSHA: manifestSHA,
		class: ClassUnverified, state: StateActive, listedAt: runtime.ChainHeight(),
	}
	listings.Set(pad(l.id), l)
	current.Set(path, l.id)
	if old != nil {
		shelf.Remove(pad(old.id)) // it expired
	}
	shelf.Set(pad(l.id), true)
	chain.Emit("Listed", "id", itoa(l.id), "path", path, "seller", seller.String(), "price", itoa(price),
		"until", itoa(until), "manifest", manifestSHA)
	return l.id
}

// Cancel withdraws an active listing and unlocks the application. Seller only.
func Cancel(cur realm, id int64) {
	l := mustListing(id)
	if cur.Previous().Address() != l.seller {
		panic("only the seller may cancel")
	}
	if s := l.stateNow(); s != StateActive {
		panic("the listing is " + s)
	}
	l.state, l.closedAt = StateCancelled, runtime.ChainHeight()
	shelf.Remove(pad(id))
	deeds.Release(cross(cur), l.path)
	chain.Emit("Cancelled", "id", itoa(id), "path", l.path)
}

// Unlock releases a deed that was consigned here but not listed. Owner only.
func Unlock(cur realm, path string) {
	if deeds.Owner(path) != cur.Previous().Address() {
		panic("only the deed's owner may unlock")
	}
	if l := latest(path); l != nil && l.stateNow() == StateActive {
		panic("the application is listed; cancel listing " + itoa(l.id))
	}
	deeds.Release(cross(cur), path)
}

// Claim pays account everything it is owed. Anyone may call it; the coins can
// only go to account.
func Claim(cur realm, account address) {
	amount, err := ledger.WithdrawAll(account.String())
	if err != nil {
		panic(err)
	}
	if amount == 0 {
		panic("nothing to claim")
	}
	coinio.Payout(0, cur, account, Denom, amount)
	chain.Emit("Claimed", "to", account.String(), "amount", itoa(amount))
}

// --- buyers ---

// Buy pays exactly the price and receives the application. The caller becomes
// the deed's owner. The purchase is refused if the application's free treasury,
// [Net], is below minTreasury ugnot (negative to accept an application that owes
// more than it holds), or if the listing's class and report are not acceptClass and
// acceptReport, the report's SHA-256 ("" for an unverified listing). Direct wallet
// calls only.
func Buy(cur realm, id, minTreasury int64, acceptClass, acceptReport string) {
	buyer, amount := coinio.Receive(0, cur, Denom)
	l := mustListing(id)
	if s := l.stateNow(); s != StateActive {
		panic("the listing is " + s)
	}
	if buyer == l.seller {
		panic("the seller cannot buy their own listing")
	}
	if l.class == ClassNone {
		panic("this application is rated non-transferable")
	}
	if l.class != acceptClass {
		panic("the listing's class is " + l.class + ", not " + strconv.Quote(acceptClass))
	}
	if l.reportSHA != acceptReport {
		panic("the listing's report is not the one accepted")
	}
	if amount != l.price {
		panic("send exactly " + itoa(l.price) + Denom)
	}
	net := Net(l.path)
	if net < minTreasury {
		panic("the free treasury is " + itoa(net) + Denom + ", less than the minimum asked")
	}

	l.state, l.buyer, l.closedAt = StateSold, buyer, runtime.ChainHeight()
	shelf.Remove(pad(id))
	credited, fee := ledger.MustDeposit(l.seller.String(), amount, FeeBps)
	sales++
	volume += amount
	deeds.Convey(cross(cur), l.path, buyer)

	if deeds.Owner(l.path) != buyer {
		panic("the deed did not reach the buyer")
	}
	chain.Emit("Sold", "id", itoa(id), "path", l.path, "seller", l.seller.String(), "buyer", buyer.String(),
		"price", itoa(amount), "credited", itoa(credited), "fee", itoa(fee), "net", itoa(net))
}

// --- the verifier ---

// Attest sets an active listing's class, citing a published report: what was
// checked, against which source, and what the buyer does not receive. Verifier
// only. The class describes this listing, not the application forever.
func Attest(cur realm, id int64, class, reportURI, reportSHA string) {
	if cur.Previous().Address() != verifier {
		panic("verifier only")
	}
	l := mustListing(id)
	if s := l.stateNow(); s != StateActive {
		panic("the listing is " + s)
	}
	switch class {
	case ClassFull, ClassPartial, ClassNone:
		assertDocument(reportURI, reportSHA)
	case ClassUnverified:
		if reportURI != "" || reportSHA != "" {
			panic("an unverified listing carries no report")
		}
	default:
		panic("unknown class")
	}
	l.class, l.reportURI, l.reportSHA = class, reportURI, reportSHA
	chain.Emit("Attested", "id", itoa(id), "class", class, "report", reportSHA, "verifier", verifier.String())
}

// --- roles: each moves in two steps ---

func NominateVerifier(cur realm, to address) {
	if cur.Previous().Address() != verifier {
		panic("verifier only")
	}
	assertRole(to)
	nextVerifier = to
	chain.Emit("VerifierNominated", "to", to.String())
}

func AcceptVerifier(cur realm) {
	who := cur.Previous().Address()
	if nextVerifier == "" || who != nextVerifier {
		panic("caller is not the nominee")
	}
	verifier, nextVerifier = who, ""
	chain.Emit("VerifierChanged", "to", who.String())
}

func NominateFeeRecipient(cur realm, to address) {
	if cur.Previous().Address() != feeRecipient {
		panic("fee recipient only")
	}
	assertRole(to)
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

// Treasury is the application's gross ugnot balance, read from the chain. It
// says nothing about what the application owes.
func Treasury(path string) int64 { return coinio.HeldAt(chain.PackageAddress(path), Denom) }

// Net is Treasury less what the application reports owing in deeds. An
// application that reports nothing has a Net equal to its Treasury.
func Net(path string) int64 { return Treasury(path) - deeds.Owed(path) }

// Shelf returns the ids of listings that may still be active, newest first,
// separated by commas: at most limit of them, up to 100, after skipping offset.
// Each application appears once at most. One whose lock has ended stays until it is
// listed again: check [State].
func Shelf(offset, limit int) string {
	if offset < 0 || limit < 1 || limit > 100 {
		panic("offset must not be negative and limit must be 1..100")
	}
	var out []string
	shelf.ReverseIterateByOffset(offset, limit, func(key string, _ any) bool {
		id, _ := strconv.ParseInt(key, 10, 64)
		out = append(out, itoa(id))
		return false
	})
	return strings.Join(out, ",")
}

// Shelved is the number of listings [Shelf] can return.
func Shelved() int { return shelf.Size() }

// Quote splits a listing's price.
func Quote(id int64) (price, fee, toSeller int64) {
	l := mustListing(id)
	f, err := feeledger.FeeFor(l.price, FeeBps)
	if err != nil {
		panic(err)
	}
	return l.price, f, l.price - f
}

func State(id int64) string       { return mustListing(id).stateNow() }
func Class(id int64) string       { return mustListing(id).class }
func Count() int64                { return int64(listings.Size()) }
func Sales() int64                { return sales }
func Volume() int64               { return volume }
func Verifier() address           { return verifier }
func FeeRecipient() address       { return feeRecipient }
func ClaimableOf(a address) int64 { return ledger.BalanceOf(a.String()) }
func FeesAccrued() int64          { return ledger.FeesAccrued() }
func Liabilities() int64          { return ledger.Liabilities() }
func Held() int64                 { return coinio.HeldAt(self, Denom) }

// ActiveListing returns the id of the application's active listing, or -1.
func ActiveListing(path string) int64 {
	if l := latest(path); l != nil && l.stateNow() == StateActive {
		return l.id
	}
	return -1
}

// JSON returns one listing as a JSON object, for clients.
func JSON(id int64) string {
	l := mustListing(id)
	return `{"id":` + itoa(l.id) + `,"path":` + strconv.Quote(l.path) + `,"seller":"` + l.seller.String() +
		`","buyer":"` + l.buyer.String() + `","price":` + itoa(l.price) + `,"until":` + itoa(l.until) +
		`,"manifestURI":` + strconv.Quote(l.manifestURI) + `,"manifestSHA":"` + l.manifestSHA +
		`","class":"` + l.class + `","reportURI":` + strconv.Quote(l.reportURI) + `,"reportSHA":"` + l.reportSHA +
		`","state":"` + l.stateNow() + `","listedAt":` + itoa(l.listedAt) + `,"closedAt":` + itoa(l.closedAt) +
		`,"treasury":` + itoa(Treasury(l.path)) + `,"net":` + itoa(Net(l.path)) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// --- internals ---

// stateNow is the only definition of "active": the lock this listing was made
// under must still be in force, and still be held by this realm.
func (l *listing) stateNow() string {
	if l.state != StateActive {
		return l.state
	}
	agent, _, seq, live := deeds.Consignment(l.path)
	if !live || agent != self || seq != l.seq {
		return StateExpired
	}
	return StateActive
}

func latest(path string) *listing {
	v := current.Get(path)
	if v == nil {
		return nil
	}
	return mustListing(v.(int64))
}

func mustListing(id int64) *listing {
	if id < 0 || id >= Count() {
		panic("unknown listing")
	}
	return listings.Get(pad(id)).(*listing)
}

func assertRole(a address) {
	if !a.IsValid() || string(a) != strings.ToLower(string(a)) || a == self {
		panic("address must be valid, lowercase, and not this realm")
	}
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

// pad makes ids sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}

// Render shows the market, or one listing when path is its id.
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseInt(path, 10, 64)
		if err != nil || id < 0 || id >= Count() {
			return "unknown listing\n"
		}
		return renderListing(mustListing(id))
	}
	out := "# Nile\n\nBuy and sell complete Gno applications: control and treasury in one transaction.\n\n"
	out += "Listings: " + itoa(Count()) + " · sales: " + itoa(sales) + " · volume: " + itoa(volume) + Denom + " · fee: 2.5% of a completed sale\n\n"
	out += "| id | application | price | free treasury | class | state |\n|---|---|---|---|---|---|\n"
	shelf.ReverseIterateByOffset(0, RenderLimit, func(key string, _ any) bool {
		id, _ := strconv.ParseInt(key, 10, 64)
		l := mustListing(id)
		out += "| " + itoa(l.id) + " | " + sanitize.TableCell(l.path) + " | " + itoa(l.price) + Denom + " | " +
			itoa(Net(l.path)) + Denom + " | " + l.class + " | " + l.stateNow() + " |\n"
		return false
	})
	return out
}

func renderListing(l *listing) string {
	out := "# listing " + itoa(l.id) + "\n\n- application: " + sanitize.InlineText(l.path) + "\n- state: " + l.stateNow() +
		"\n- price: " + itoa(l.price) + Denom + "\n- seller: " + l.seller.String() + "\n"
	if l.buyer != "" {
		out += "- buyer: " + l.buyer.String() + "\n"
	}
	if l.stateNow() == StateActive {
		out += "- locked until height: " + itoa(l.until) + "\n"
	}
	out += "\n## Verified on chain\n\n- current deed owner: " + deeds.Owner(l.path).String() +
		"\n- treasury: " + itoa(Treasury(l.path)) + Denom + ", of which " + itoa(Net(l.path)) + Denom + " is free by the application's own report" +
		"\n\n## Declared by the seller, not verified by this code\n\n- manifest: " + sanitize.InlineText(l.manifestURI) +
		"\n- manifest SHA-256: " + l.manifestSHA + "\n\n## Transferability: " + l.class + "\n\n"
	if l.class == ClassUnverified {
		return out + "Nobody has reviewed whether this application obeys its deed.\n"
	}
	return out + "- report: " + sanitize.InlineText(l.reportURI) + "\n- report SHA-256: " + l.reportSHA + "\n"
}
