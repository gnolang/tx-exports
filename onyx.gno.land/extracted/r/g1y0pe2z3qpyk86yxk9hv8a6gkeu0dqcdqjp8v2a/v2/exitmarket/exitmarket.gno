package exitmarket

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

const (
	RealmPath     = "gno.land/r/g1y0pe2z3qpyk86yxk9hv8a6gkeu0dqcdqjp8v2a/v2/exitmarket"
	Denom         = "ugnot"
	ClaimActive   = "active"
	ClaimRedeemed = "redeemed"
	MaxPageSize   = 100
	maxInt64      = int64(9223372036854775807)
)

type Position struct {
	ID             int64
	OriginalAmount int64
	Maturity       int64 // Unix seconds, enforced against chain time.
	Creator        address
}

type Claim struct {
	ID              int64
	PositionID      int64
	Owner           address
	RemainingAmount int64
	ReservedAmount  int64 // Principal reserved by active listings or future auctions.
	Status          string
}

var (
	positions            = make(map[int64]Position)
	claims               = make(map[int64]Claim)
	lastPositionID       int64
	lastClaimID          int64
	outstandingPrincipal int64
)

// CreateLock accepts exactly one positive native GNOT payment. There is no
// caller-supplied amount: the direct MsgCall's received coins set principal.
func CreateLock(cur realm, maturity int64) int64 {
	assertDirectCaller(cur)
	amount := receivedPrincipal()
	if maturity <= time.Now().Unix() {
		panic("maturity must be in the future")
	}
	if amount > maxInt64-outstandingPrincipal {
		panic("principal overflow")
	}
	if lastPositionID == maxInt64 || lastClaimID == maxInt64 {
		panic("ID space exhausted")
	}
	if EscrowBalance() < outstandingPrincipal+amount {
		panic("deposit is not backed by escrow")
	}

	owner := cur.Previous().Address()
	lastPositionID++
	lastClaimID++
	positions[lastPositionID] = Position{lastPositionID, amount, maturity, owner}
	claims[lastClaimID] = Claim{lastClaimID, lastPositionID, owner, amount, 0, ClaimActive}
	outstandingPrincipal += amount
	chain.Emit("LockCreated", "position_id", idString(lastPositionID),
		"claim_id", idString(lastClaimID), "owner", owner.String(),
		"amount_ugnot", idString(amount), "maturity", idString(maturity))
	return lastClaimID
}

// Redeem pays the current owner once, at or after the position's maturity.
// No external realm or caller-supplied banker receives spending authority.
func Redeem(cur realm, claimID int64) int64 {
	assertDirectCaller(cur)
	assertNoPayment()
	c := GetClaim(claimID)
	if c.Owner != cur.Previous().Address() {
		panic("only the current owner may redeem")
	}
	if c.Status != ClaimActive || c.RemainingAmount <= 0 {
		panic("claim already redeemed")
	}
	if time.Now().Unix() < GetPosition(c.PositionID).Maturity {
		panic("claim has not matured")
	}
	if c.ReservedAmount != 0 {
		panic("release claim reservations before redemption")
	}
	amount := c.RemainingAmount
	if outstandingPrincipal < amount || EscrowBalance() < outstandingPrincipal {
		panic("escrow accounting mismatch")
	}
	c.RemainingAmount = 0
	c.Status = ClaimRedeemed
	claims[claimID] = c
	outstandingPrincipal -= amount
	// Banker panics propagate: a failed chain transaction must roll back both
	// these state writes and the payout. Verify this on a chain before release.
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), c.Owner, chain.Coins{{Denom, amount}})
	chain.Emit("ClaimRedeemed", "claim_id", idString(claimID),
		"owner", c.Owner.String(), "amount_ugnot", idString(amount))
	return amount
}

// Queries return values, never pointers to persistent records.
func GetPosition(id int64) Position {
	p, ok := positions[id]
	if !ok {
		panic("position not found")
	}
	return p
}

func GetClaim(id int64) Claim {
	c, ok := claims[id]
	if !ok {
		panic("claim not found")
	}
	return c
}

// ListClaims returns ascending IDs strictly after afterID, including redeemed
// claims. Pass the last returned ID as the next cursor; empty means finished.
// Global pagination bounds both work and result size, without scanning owners.
func ListClaims(afterID int64, limit int) []Claim {
	if afterID < 0 {
		panic("cursor must be nonnegative")
	}
	if limit < 1 || limit > MaxPageSize {
		panic("limit must be between 1 and 100")
	}
	page := make([]Claim, 0)
	if afterID >= lastClaimID {
		return page
	}
	id := afterID
	for len(page) < limit && id < lastClaimID {
		id++
		page = append(page, claims[id])
	}
	return page
}

func OutstandingPrincipal() int64 { return outstandingPrincipal }

// Unsolicited bank transfers are surplus, never new claims. Therefore the
// backing invariant is balance >= principal, rather than equality.
func EscrowBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(RealmPath), Denom)
}

func Render(path string) string {
	if path == "listings" {
		return renderListings()
	}
	if path != "" {
		return "Unknown path. Use the realm root for the first 20 claims."
	}
	out := "# ExitMarket - testnet time locks\n\n"
	out += "Escrowed native tokens; no interest or new tokens are created.\n\n"
	out += "Outstanding principal: " + idString(outstandingPrincipal) + " ugnot\n\n"
	out += "Realm balance: " + idString(EscrowBalance()) + " ugnot\n\n"
	out += "| Claim | Position | Owner | Remaining ugnot | Maturity (Unix seconds) | Status |\n"
	out += "| --- | --- | --- | --- | --- | --- |\n"
	for _, c := range ListClaims(0, 20) {
		p := GetPosition(c.PositionID)
		out += "| " + idString(c.ID) + " | " + idString(p.ID) + " | " + c.Owner.String() +
			" | " + idString(c.RemainingAmount) + " | " + idString(p.Maturity) + " | " + c.Status + " |\n"
	}
	return out + "\nUse ListClaims(afterID, limit) for subsequent pages (maximum 100).\n"
}

func assertDirectCaller(cur realm) {
	if !cur.IsCurrent() || cur.PkgPath() != RealmPath {
		panic("invalid realm capability")
	}
	// IsUserCall rejects intermediary and MsgRun realms. IsUser is too broad:
	// MsgRun could consume the origin-send envelope before reaching this realm.
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a wallet using MsgCall")
	}
}

func idString(value int64) string { return strconv.FormatInt(value, 10) }

const (
	ListingActive    = "active"
	ListingCancelled = "cancelled"
	ListingSold      = "sold"
	ListingExpired   = "expired"
)

type Listing struct {
	ID           int64
	ClaimID      int64
	Seller       address
	Amount       int64
	Price        int64 // Total price for this amount, in ugnot; no prorating or rounding.
	Maturity     int64
	Status       string
	Buyer        address
	BuyerClaimID int64
}

var (
	listings      = make(map[int64]Listing)
	lastListingID int64
)

func CreateListing(cur realm, claimID, amount, price int64) int64 {
	assertDirectCaller(cur)
	assertUnfundedAction()
	if price <= 0 {
		panic("price must be positive")
	}
	if amount > 0 && price > amount {
		panic("asking price cannot exceed claim face value")
	}
	if lastListingID == maxInt64 {
		panic("listing ID space exhausted")
	}
	seller := cur.Previous().Address()
	reserveClaim(claimID, seller, amount)
	lastListingID++
	listings[lastListingID] = Listing{
		ID: lastListingID, ClaimID: claimID, Seller: seller, Amount: amount,
		Price: price, Maturity: GetPosition(GetClaim(claimID).PositionID).Maturity, Status: ListingActive,
	}
	chain.Emit("ListingCreated", "listing_id", idString(lastListingID), "claim_id", idString(claimID),
		"seller", seller.String(), "amount_ugnot", idString(amount), "price_ugnot", idString(price))
	return lastListingID
}

func CancelListing(cur realm, listingID int64) {
	assertDirectCaller(cur)
	assertUnfundedAction()
	l := listingRecord(listingID)
	if l.Seller != cur.Previous().Address() {
		panic("only the seller may cancel")
	}
	if l.Status != ListingActive {
		panic("listing is not active")
	}
	releaseClaim(l.ClaimID, l.Seller, l.Amount)
	l.Status = ListingCancelled
	listings[listingID] = l
	chain.Emit("ListingCancelled", "listing_id", idString(listingID))
}

// Anyone can release an expired reservation, including after maturity. Queries
// report expiry immediately, without requiring this transaction first.
func ExpireListing(cur realm, listingID int64) {
	assertDirectCaller(cur)
	assertUnfundedAction()
	l := listingRecord(listingID)
	if l.Status != ListingActive {
		panic("listing is not active")
	}
	if time.Now().Unix() < l.Maturity {
		panic("listing has not expired")
	}
	releaseClaim(l.ClaimID, l.Seller, l.Amount)
	l.Status = ListingExpired
	listings[listingID] = l
	chain.Emit("ListingExpired", "listing_id", idString(listingID))
}

func BuyListing(cur realm, listingID int64) int64 {
	assertDirectCaller(cur)
	l := listingRecord(listingID)
	if l.Status != ListingActive {
		panic("listing is not active")
	}
	if time.Now().Unix() >= l.Maturity {
		panic("listing has expired")
	}
	buyer := cur.Previous().Address()
	if buyer == l.Seller {
		panic("seller cannot buy own listing")
	}
	if receivedPrincipal() != l.Price {
		panic("attach the exact listing price")
	}
	// Payment proceeds are on top of backing; never pay the seller from principal.
	// Subtraction avoids overflowing principal + asking price.
	balance := EscrowBalance()
	if balance < outstandingPrincipal || balance-outstandingPrincipal < l.Price {
		panic("sale payment is not backed by received funds")
	}
	claimID := transferReservedClaim(l.ClaimID, l.Seller, buyer, l.Amount)
	l.Status = ListingSold
	l.Buyer = buyer
	l.BuyerClaimID = claimID
	listings[listingID] = l
	banker.NewBanker(banker.BankerTypeOriginSend, cur).SendCoins(
		cur.Address(), l.Seller, chain.Coins{{Denom, l.Price}})
	chain.Emit("ClaimSold", "listing_id", idString(listingID), "claim_id", idString(claimID),
		"position_id", idString(GetClaim(claimID).PositionID), "seller", l.Seller.String(),
		"buyer", buyer.String(), "amount_ugnot", idString(l.Amount), "price_ugnot", idString(l.Price))
	return claimID
}

func listingRecord(id int64) Listing {
	l, ok := listings[id]
	if !ok {
		panic("listing not found")
	}
	return l
}

func GetListing(id int64) Listing {
	l := listingRecord(id)
	if l.Status == ListingActive && time.Now().Unix() >= l.Maturity {
		l.Status = ListingExpired
	}
	return l
}

// Bounded global history, including sold/cancelled/expired entries. Filter the
// returned page for active listings; use its last ID as the exclusive cursor.
func GetListings(afterID int64, limit int) []Listing {
	if afterID < 0 {
		panic("cursor must be nonnegative")
	}
	if limit < 1 || limit > MaxPageSize {
		panic("limit must be between 1 and 100")
	}
	page := make([]Listing, 0)
	id := afterID
	for len(page) < limit && id < lastListingID {
		id++
		page = append(page, GetListing(id))
	}
	return page
}

func renderListings() string {
	out := "# ExitMarket listings - testnet\n\n| ID | Claim | Seller | Face ugnot | Ask ugnot | Maturity (Unix seconds) | Status |\n| --- | --- | --- | --- | --- | --- | --- |\n"
	for _, l := range GetListings(0, 20) {
		out += "| " + idString(l.ID) + " | " + idString(l.ClaimID) + " | " + l.Seller.String() +
			" | " + idString(l.Amount) + " | " + idString(l.Price) + " | " + idString(l.Maturity) + " | " + l.Status + " |\n"
	}
	return out + "\nGetListings(afterID, limit) provides further pages (maximum 100).\n"
}

// Internal reservation and settlement primitives are shared dependencies for
// future funded offers and auctions. They never change total principal or its
// maturity. Do not export these helpers or grant external spending capabilities.
func reserveClaim(claimID int64, owner address, amount int64) {
	c := GetClaim(claimID)
	if c.Owner != owner {
		panic("only the current owner may list")
	}
	if c.Status != ClaimActive || time.Now().Unix() >= GetPosition(c.PositionID).Maturity {
		panic("claim is not eligible for sale")
	}
	if amount <= 0 || amount > c.RemainingAmount-c.ReservedAmount {
		panic("amount exceeds available claim principal or is not positive")
	}
	c.ReservedAmount += amount
	claims[claimID] = c
}

func releaseClaim(claimID int64, owner address, amount int64) {
	c := GetClaim(claimID)
	if c.Owner != owner || amount <= 0 || amount > c.ReservedAmount {
		panic("claim reservation mismatch")
	}
	c.ReservedAmount -= amount
	claims[claimID] = c
}

func transferReservedClaim(claimID int64, seller, buyer address, amount int64) int64 {
	c := GetClaim(claimID)
	if c.Owner != seller || c.Status != ClaimActive || amount <= 0 ||
		c.ReservedAmount < amount || c.ReservedAmount > c.RemainingAmount {
		panic("claim reservation mismatch")
	}
	if c.RemainingAmount == amount {
		c.Owner = buyer
		c.ReservedAmount = 0
		claims[claimID] = c
		return claimID
	}
	if lastClaimID == maxInt64 {
		panic("ID space exhausted")
	}
	c.RemainingAmount -= amount
	c.ReservedAmount -= amount
	claims[claimID] = c
	lastClaimID++
	claims[lastClaimID] = Claim{lastClaimID, c.PositionID, buyer, amount, 0, ClaimActive}
	return lastClaimID
}

// These non-crossing helpers only read the payment envelope. Caller identity
// always comes from cur.Previous(), never unsafe.OriginCaller. Entry points
// MUST pair these helpers with assertDirectCaller before reading the envelope:
// only a direct MsgCall guarantees the attached funds reached this realm.
func receivedPrincipal() int64 {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("attach exactly one positive ugnot payment")
	}
	return sent[0].Amount
}

func assertNoPayment() {
	if len(unsafe.OriginSend()) != 0 {
		panic("redemption does not accept payment")
	}
}

func assertUnfundedAction() {
	if len(unsafe.OriginSend()) != 0 {
		panic("this action does not accept payment")
	}
}
