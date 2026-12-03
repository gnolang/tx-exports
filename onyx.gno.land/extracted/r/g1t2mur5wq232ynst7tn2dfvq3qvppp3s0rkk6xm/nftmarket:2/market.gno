package nftmarket

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
)

// errPrefix is prepended to every panic so errors are traceable to this realm.
const errPrefix = "market:"

const (
	gnotDenom            = "ugnot"
	maxListingPrice      = int64(9000000000000000000)
	maxListingsPage      = 100
	maxFeeBPS            = 5000 // 50%
	maxExpireSeconds     = 7776000 // 90 days
	seedPriceUGNOT       = int64(10000000000000000000) // 10 GNOT in ugnot
	minDistinctBuyers    = 3
	saleCooldownHours    = 24
	staleDays            = 7
	veryStaleDays        = 14
	maxTotalSales        = 10000
	maxSalesPerToken     = 10
	maxSalesPerQuery     = 10
	ugnotPerGnot         = int64(1000000000000000000)
)

var (
	listings         []*Listing
	nextListingID    = 1
	admin            address
	paused           bool
	feeMode          string // "flat" or "percent"
	feeValue         int64
	collectionRealms = make(map[string]string) // collectionID -> realm path
	offers           []*Offer
	nextOfferID      = 1
	sales            []*SaleRecord
	realmInitTime    int64
)

type Listing struct {
	ID             int
	CollectionID   string
	TokenID        int
	Seller         address
	Price          int64
	ExpiresAt      int64
	CreatedAt      int64
	QuoteSource    string
	QuoteFreshness int64
}

type SaleRecord struct {
	CollectionID string
	TokenID      int
	Amount       int64
	Timestamp    int64
	Buyer        address
	Seller       address
}

type QuoteResult struct {
	Amount        int64
	Source        string
	FreshnessDays int64
	Stale         bool
	VeryStale     bool
}

type Offer struct {
	ID           int
	CollectionID string
	TokenID      int
	Buyer        address
	Seller       address
	Price        int64
	ExpiresAt    int64
	CreatedAt    int64
}

func init(cur realm) {
	if prev := cur.Previous(); prev != nil {
		admin = prev.Address()
	}
	paused = false
	feeMode = "flat"
	feeValue = 0
	realmInitTime = runtime.Now().Unix()
}

// --- Guard helpers ---

func requireNotPaused() {
	if paused {
		panic(errPrefix + " paused: marketplace is temporarily halted")
	}
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(errPrefix + " unauthorized: only the admin can perform this action")
	}
}

func requireValidAddress(addr address, field string) {
	if !addr.IsValid() {
		panic(errPrefix + " invalid address: " + field + " is not a valid Gno address")
	}
}

func requirePositiveAmount(amount int64, field string) {
	if amount <= 0 {
		panic(errPrefix + " invalid amount: " + field + " must be greater than zero")
	}
}

// --- Public mutating functions ---

func RegisterCollection(cur realm, collectionID string, realmPath string) {
	requireAdmin(cur)
	requireNotPaused()

	if collectionID == "" {
		panic(errPrefix + " invalid collection: collection ID cannot be empty")
	}
	if realmPath == "" {
		panic(errPrefix + " invalid realm: realm path cannot be empty")
	}

	collectionRealms[collectionID] = realmPath

	chain.Emit("CollectionRegistered", "collection", collectionID, "realm", realmPath)
}

func SetPaused(cur realm, pausedVal bool) {
	requireAdmin(cur)
	paused = pausedVal
	chain.Emit("PausedUpdated", "paused", strconv.FormatBool(pausedVal))
}

func SetFee(cur realm, mode string, value int64) {
	requireAdmin(cur)
	requireNotPaused()

	if mode != "flat" && mode != "percent" {
		panic(errPrefix + " invalid fee mode: must be 'flat' or 'percent'")
	}
	if mode == "percent" && (value < 0 || value > maxFeeBPS) {
		panic(errPrefix + " invalid fee value: percent fee must be between 0 and " + strconv.FormatInt(maxFeeBPS, 10) + " bps")
	}
	if mode == "flat" && value < 0 {
		panic(errPrefix + " invalid fee value: flat fee must be non-negative")
	}

	feeMode = mode
	feeValue = value

	chain.Emit("FeeUpdated", "mode", mode, "value", strconv.FormatInt(value, 10))
}

func List(cur realm, collectionID string, tokenID int, expectedPrice int64, expiresAt int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	seller := requireNoPayment(cur)

	owner := callOwnerOf(collectionID, tokenID)
	if owner != seller {
		panic(errPrefix + " unauthorized: caller is not the owner of this token")
	}

	if expectedPrice <= 0 {
		panic(errPrefix + " invalid amount: expected quote must be greater than zero")
	}
	if expectedPrice > maxListingPrice {
		panic(errPrefix + " invalid amount: expected quote exceeds maximum allowed")
	}

	now := runtime.Now().Unix()
	if expiresAt <= now {
		panic(errPrefix + " invalid expiry: expiresAt must be in the future")
	}
	if expiresAt-now > maxExpireSeconds {
		panic(errPrefix + " invalid expiry: expiresAt must be within 90 days")
	}

	// Expected-quote guard: validate against current on-chain quote
	quote := selectQuote(collectionID, tokenID)
	if quote.Source == "block" {
		panic(errPrefix + " unavailable: no fresh quote available for this token")
	}
	if quote.VeryStale {
		panic(errPrefix + " stale: quote has expired; make an offer to refresh pricing")
	}
	if expectedPrice != quote.Amount {
		panic(errPrefix + " invalid price: expected quote does not match current on-chain quote")
	}

	listings = removeListingByToken(collectionID, tokenID)

	listing := &Listing{
		ID:             nextListingID,
		CollectionID:   collectionID,
		TokenID:        tokenID,
		Seller:         seller,
		Price:          quote.Amount,
		ExpiresAt:      expiresAt,
		CreatedAt:      now,
		QuoteSource:    quote.Source,
		QuoteFreshness: quote.FreshnessDays,
	}
	listings = append(listings, listing)
	nextListingID++

	chain.Emit("Listed", "listing", strconv.Itoa(listing.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"seller", seller.String(), "price", strconv.FormatInt(quote.Amount, 10), "currency", gnotDenom,
		"expires_at", strconv.FormatInt(expiresAt, 10), "quote_source", quote.Source,
		"quote_freshness", strconv.FormatInt(quote.FreshnessDays, 10))
}

func Cancel(cur realm, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()

	listing := findListingByToken(collectionID, tokenID)
	if listing == nil {
		panic(errPrefix + " not found: no active listing for token #" + strconv.Itoa(tokenID))
	}
	if listing.Seller != caller {
		owner := callOwnerOf(collectionID, tokenID)
		if owner == listing.Seller {
			panic(errPrefix + " unauthorized: only the seller can cancel this listing")
		}
	}

	listings = removeListing(listing.ID)

	chain.Emit("ListingClosed", "listing", strconv.Itoa(listing.ID), "status", "cancelled",
		"seller", listing.Seller.String())
}

func Buy(cur realm, collectionID string, tokenID int, expectedPrice int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	buyer := requireDirectUser(cur)

	listing := findListingByToken(collectionID, tokenID)
	if listing == nil {
		panic(errPrefix + " not found: no active listing for token #" + strconv.Itoa(tokenID))
	}

	// Expected-quote guard: validate against current on-chain quote
	quote := selectQuote(collectionID, tokenID)
	if quote.Source == "block" || quote.VeryStale {
		panic(errPrefix + " stale: quote is unavailable or expired; refresh and retry")
	}
	if expectedPrice != quote.Amount {
		panic(errPrefix + " invalid price: quote has changed; refresh page and retry with current quote")
	}

	// Use the current quote amount as the settlement price
	price := quote.Amount

	if listing.Price != price {
		panic(errPrefix + " invalid state: listing price no longer matches current quote")
	}

	seller := callOwnerOf(collectionID, tokenID)
	if seller != listing.Seller {
		panic(errPrefix + " invalid state: token ownership has changed since listing")
	}
	if buyer == seller {
		panic(errPrefix + " unauthorized: owner cannot buy their own NFT")
	}

	if !callIsApprovedOrOwner(cur, listing.Seller, collectionID, tokenID) {
		panic(errPrefix + " unauthorized: marketplace is not approved to transfer this token")
	}

	sent := unsafe.OriginSend()
	sentAmount := int64(0)
	if len(sent) == 1 {
		sentAmount = sent.AmountOf(gnotDenom)
	}
	if sentAmount < price {
		panic(errPrefix + " invalid payment: sent " + strconv.FormatInt(sentAmount, 10) + " " + gnotDenom +
			" but quote price is " + strconv.FormatInt(price, 10) + " " + gnotDenom)
	}

	fee := calculateFee(price)
	royalty := callGetRoyaltyBPS(collectionID, tokenID)
	royaltyAmount := safeRoyalty(price, royalty)
	sellerAmount := price - fee - royaltyAmount
	excess := sentAmount - price

	listings = removeListing(listing.ID)

	// Record the sale before transferring
	recordSale(cur, collectionID, tokenID, price, buyer, seller)

	callTransferFrom(cur, listing.Seller, buyer, collectionID, tokenID)

	if fee > 0 {
		sendRealmCoins(cur, admin, fee)
	}
	if royaltyAmount > 0 {
		creator := callGetCreator(collectionID, tokenID)
		sendRealmCoins(cur, creator, royaltyAmount)
	}
	if sellerAmount > 0 {
		sendRealmCoins(cur, seller, sellerAmount)
	}
	if excess > 0 {
		sendRealmCoins(cur, buyer, excess)
	}

	chain.Emit("Sold", "listing", strconv.Itoa(listing.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"buyer", buyer.String(), "seller", seller.String(), "price", strconv.FormatInt(price, 10),
		"currency", gnotDenom, "fee_bps", strconv.FormatInt(feeValue, 10),
		"royalty_bps", strconv.FormatInt(royalty, 10),
		"sent", strconv.FormatInt(sentAmount, 10), "refunded", strconv.FormatInt(excess, 10),
		"quote_source", quote.Source, "quote_freshness", strconv.FormatInt(quote.FreshnessDays, 10))
}

// --- Offer functions ---

func MakeOffer(cur realm, collectionID string, tokenID int, price int64, expiresAt int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	buyer := requireDirectUser(cur)

	owner := callOwnerOf(collectionID, tokenID)
	if buyer == owner {
		panic(errPrefix + " unauthorized: token owner cannot make an offer on their own token")
	}

	requirePositiveAmount(price, "offer price")
	if price > maxListingPrice {
		panic(errPrefix + " invalid amount: offer price exceeds maximum allowed")
	}

	now := runtime.Now().Unix()
	if expiresAt <= now {
		panic(errPrefix + " invalid expiry: expiresAt must be in the future")
	}
	if expiresAt-now > maxExpireSeconds {
		panic(errPrefix + " invalid expiry: expiresAt must be within 90 days")
	}

	// Remove any existing offer for this token by this buyer
	offers = removeOfferByTokenBuyer(collectionID, tokenID, buyer)

	offer := &Offer{
		ID:           nextOfferID,
		CollectionID: collectionID,
		TokenID:      tokenID,
		Buyer:        buyer,
		Seller:       owner,
		Price:        price,
		ExpiresAt:    expiresAt,
		CreatedAt:    now,
	}
	offers = append(offers, offer)
	nextOfferID++

	chain.Emit("OfferMade", "offer", strconv.Itoa(offer.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"buyer", buyer.String(), "seller", owner.String(), "price", strconv.FormatInt(price, 10),
		"currency", gnotDenom, "expires_at", strconv.FormatInt(expiresAt, 10))
}

func TakeOffer(cur realm, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	requireNotPaused()

	seller := requireDirectUser(cur)

	offer := findOfferByToken(collectionID, tokenID)
	if offer == nil {
		panic(errPrefix + " not found: no active offer for token #" + strconv.Itoa(tokenID))
	}
	if offer.Seller != seller {
		panic(errPrefix + " unauthorized: only the token owner can accept an offer")
	}
	if offer.Buyer == seller {
		panic(errPrefix + " unauthorized: offer buyer cannot be the seller")
	}

	now := runtime.Now().Unix()
	if now >= offer.ExpiresAt {
		panic(errPrefix + " invalid state: offer has expired")
	}

	if !callIsApprovedOrOwner(cur, offer.Seller, collectionID, tokenID) {
		panic(errPrefix + " unauthorized: marketplace is not approved to transfer this token")
	}

	price := offer.Price

	// Record the sale before transferring
	recordSale(cur, collectionID, tokenID, price, offer.Buyer, offer.Seller)

	sent := unsafe.OriginSend()
	sentAmount := int64(0)
	if len(sent) == 1 {
		sentAmount = sent.AmountOf(gnotDenom)
	}
	if sentAmount < price {
		panic(errPrefix + " invalid payment: sent " + strconv.FormatInt(sentAmount, 10) + " " + gnotDenom +
			" but offer price is " + strconv.FormatInt(price, 10) + " " + gnotDenom)
	}

	fee := calculateFee(price)
	royalty := callGetRoyaltyBPS(collectionID, tokenID)
	royaltyAmount := safeRoyalty(price, royalty)
	sellerAmount := price - fee - royaltyAmount
	excess := sentAmount - price

	offers = removeOffer(offer.ID)

	callTransferFrom(cur, offer.Seller, offer.Buyer, collectionID, tokenID)

	if fee > 0 {
		sendRealmCoins(cur, admin, fee)
	}
	if royaltyAmount > 0 {
		creator := callGetCreator(collectionID, tokenID)
		sendRealmCoins(cur, creator, royaltyAmount)
	}
	if sellerAmount > 0 {
		sendRealmCoins(cur, seller, sellerAmount)
	}
	if excess > 0 {
		sendRealmCoins(cur, seller, excess)
	}

	chain.Emit("OfferTaken", "offer", strconv.Itoa(offer.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"buyer", offer.Buyer.String(), "seller", seller.String(), "price", strconv.FormatInt(price, 10),
		"currency", gnotDenom, "fee_bps", strconv.FormatInt(feeValue, 10),
		"royalty_bps", strconv.FormatInt(royalty, 10),
		"sent", strconv.FormatInt(sentAmount, 10), "refunded", strconv.FormatInt(excess, 10))
}

func CancelOffer(cur realm, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()

	offer := findOfferByToken(collectionID, tokenID)
	if offer == nil {
		panic(errPrefix + " not found: no active offer for token #" + strconv.Itoa(tokenID))
	}
	if offer.Buyer != caller {
		panic(errPrefix + " unauthorized: only the offer buyer can cancel this offer")
	}

	offers = removeOffer(offer.ID)

	chain.Emit("OfferCancelled", "offer", strconv.Itoa(offer.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"buyer", offer.Buyer.String())
}

// --- Read functions ---

func GetOffersPage(offset, limit int) string {
	if limit < 1 {
		limit = 1
	}
	if limit > maxListingsPage {
		limit = maxListingsPage
	}
	if offset < 0 {
		offset = 0
	}

	now := runtime.Now().Unix()
	var active []*Offer
	for _, o := range offers {
		if o.ExpiresAt > now {
			active = append(active, o)
		}
	}

	if offset >= len(active) {
		return ""
	}
	end := offset + limit
	if end > len(active) {
		end = len(active)
	}

	out := ""
	for i := offset; i < end; i++ {
		o := active[i]
		if i > offset {
			out += "|"
		}
		out += o.CollectionID + "|" + strconv.Itoa(o.TokenID) + "|" + o.Buyer.String() + "|" +
			o.Seller.String() + "|" + strconv.FormatInt(o.Price, 10) + "|" + strconv.FormatInt(o.ExpiresAt, 10)
	}
	return out
}

// --- Internal helpers ---

func findOfferByToken(collectionID string, tokenID int) *Offer {
	for _, o := range offers {
		if o.CollectionID == collectionID && o.TokenID == tokenID {
			return o
		}
	}
	return nil
}

func removeOffer(id int) {
	for i, o := range offers {
		if o.ID == id {
			offers = append(offers[:i], offers[i+1:]...)
			return
		}
	}
}

func removeOfferByTokenBuyer(collectionID string, tokenID int, buyer address) {
	for i, o := range offers {
		if o.CollectionID == collectionID && o.TokenID == tokenID && o.Buyer == buyer {
			offers = append(offers[:i], offers[i+1:]...)
			return
		}
	}
}

func GetFee() string {
	return feeMode + "|" + strconv.FormatInt(feeValue, 10)
}

func EstimateFee(price int64) int64 {
	return calculateFee(price)
}

func GetListingsPage(offset, limit int) string {
	if limit < 1 {
		limit = 1
	}
	if limit > maxListingsPage {
		limit = maxListingsPage
	}
	if offset < 0 {
		offset = 0
	}

	now := runtime.Now().Unix()
	var active []*Listing
	for _, l := range listings {
		if l.ExpiresAt > now {
			active = append(active, l)
		}
	}

	if offset >= len(active) {
		return ""
	}
	end := offset + limit
	if end > len(active) {
		end = len(active)
	}

	out := ""
	for i := offset; i < end; i++ {
		l := active[i]
		if i > offset {
			out += "|"
		}
		out += l.CollectionID + "|" + strconv.Itoa(l.TokenID) + "|" + l.Seller.String() + "|" +
			strconv.FormatInt(l.Price, 10) + "|" + strconv.FormatInt(l.ExpiresAt, 10) + "|" +
			l.QuoteSource + "|" + strconv.FormatInt(l.QuoteFreshness, 10)
	}
	return out
}

// --- Internal helpers ---

func calculateFee(price int64) int64 {
	if feeMode == "flat" {
		if feeValue > price {
			return price
		}
		return feeValue
	}
	if price > maxInt64/feeValue {
		panic(errPrefix + " overflow: fee calculation exceeds int64 range")
	}
	return (price * feeValue) / 10000
}

func safeRoyalty(amount int64, bps int64) int64 {
	if amount <= 0 || bps <= 0 {
		return 0
	}
	if amount > maxInt64/bps {
		panic(errPrefix + " overflow: royalty calculation exceeds int64 range")
	}
	return (amount * bps) / 10000
}

func findListingByToken(collectionID string, tokenID int) *Listing {
	for _, l := range listings {
		if l.CollectionID == collectionID && l.TokenID == tokenID {
			return l
		}
	}
	return nil
}

func removeListing(id int) {
	for i, l := range listings {
		if l.ID == id {
			listings = append(listings[:i], listings[i+1:]...)
			return
		}
	}
}

func removeListingByToken(collectionID string, tokenID int) {
	for i, l := range listings {
		if l.CollectionID == collectionID && l.TokenID == tokenID {
			listings = append(listings[:i], listings[i+1:]...)
			return
		}
	}
}

func requireDirectUser(cur realm) address {
	caller := cur.Previous()
	if !unsafe.PreviousRealm().IsUserCall() {
		panic(errPrefix + " unauthorized: only a direct user transaction is allowed")
	}
	return caller.Address()
}

func requireNoPayment(cur realm) address {
	owner := requireDirectUser(cur)
	if !unsafe.OriginSend().IsZero() {
		panic(errPrefix + " invalid payment: this action does not accept a payment")
	}
	return owner
}

func sendRealmCoins(cur realm, recipient address, amount int64) {
	if amount <= 0 {
		return
	}
	requireValidAddress(recipient, "recipient")
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		recipient,
		chain.NewCoins(chain.NewCoin(gnotDenom, amount)),
	)
}

// --- Cross-realm calls to collection realms ---

func getCollectionRealm(collectionID string) string {
	realmPath, ok := collectionRealms[collectionID]
	if !ok || realmPath == "" {
		panic(errPrefix + " misconfigured: collection realm not registered for " + collectionID)
	}
	return realmPath
}

func callOwnerOf(collectionID string, tokenID int) address {
	realmPath := getCollectionRealm(collectionID)
	ret := chain.Call(realmPath, "OwnerOf", tokenID)
	return address(decodeString(ret))
}

func callIsApprovedOrOwner(cur realm, caller address, collectionID string, tokenID int) bool {
	realmPath := getCollectionRealm(collectionID)
	ret := chain.Call(realmPath, "IsApprovedOrOwner", cur, caller, tokenID)
	return decodeBool(ret)
}

func callTransferFrom(cur realm, from, to address, collectionID string, tokenID int) {
	realmPath := getCollectionRealm(collectionID)
	chain.Call(realmPath, "TransferFrom", cur, from, to, tokenID)
}

func callGetRoyaltyBPS(collectionID string, tokenID int) int64 {
	realmPath := getCollectionRealm(collectionID)
	ret := chain.Call(realmPath, "GetRoyaltyBPS", tokenID)
	return decodeInt64(ret)
}

func callGetCreator(collectionID string, tokenID int) address {
	realmPath := getCollectionRealm(collectionID)
	ret := chain.Call(realmPath, "GetCreator", tokenID)
	return address(decodeString(ret))
}

// --- Quote and sale-history helpers ---

func recordSale(cur realm, collectionID string, tokenID int, amount int64, buyer address, seller address) {
	if amount <= 0 {
		return
	}
	// Manipulation defense: exclude wash trades (seller == buyer)
	if buyer == seller {
		return
	}
	// Manipulation defense: 24h cooldown per (token, buyer) pair
	now := runtime.Now().Unix()
	cooldownSeconds := saleCooldownHours * 60 * 60
	for _, s := range sales {
		if s.CollectionID == collectionID && s.TokenID == tokenID && s.Buyer == buyer {
			if now-s.Timestamp < cooldownSeconds {
				return
			}
		}
	}

	sale := &SaleRecord{
		CollectionID: collectionID,
		TokenID:      tokenID,
		Amount:       amount,
		Timestamp:    now,
		Buyer:        buyer,
		Seller:       seller,
	}
	sales = append(sales, sale)

	// Bound total state growth
	if len(sales) > maxTotalSales {
		sales = sales[len(sales)-maxTotalSales:]
	}

	chain.Emit("SaleRecorded", "collection", collectionID, "token", strconv.Itoa(tokenID),
		"amount", strconv.FormatInt(amount, 10), "buyer", buyer.String(), "seller", seller.String(),
		"timestamp", strconv.FormatInt(now, 10))
}

func salesForToken(collectionID string, tokenID int) []*SaleRecord {
	var result []*SaleRecord
	for _, s := range sales {
		if s.CollectionID == collectionID && s.TokenID == tokenID {
			result = append(result, s)
		}
	}
	return result
}

func salesForCollection(collectionID string) []*SaleRecord {
	var result []*SaleRecord
	for _, s := range sales {
		if s.CollectionID == collectionID {
			result = append(result, s)
		}
	}
	return result
}

func distinctBuyers(saleList []*SaleRecord) int {
	seen := make(map[string]bool)
	for _, s := range saleList {
		seen[s.Buyer.String()] = true
	}
	return len(seen)
}

func latestN(saleList []*SaleRecord, n int) []*SaleRecord {
	if len(saleList) <= n {
		return saleList
	}
	return saleList[len(saleList)-n:]
}

// calculateMedian returns the median of a sorted int64 slice.
// For even length, returns the integer midpoint of the two center values, rounded down.
// Overflow-safe: uses subtraction before division to avoid overflow.
func calculateMedian(amounts []int64) int64 {
	if len(amounts) == 0 {
		return 0
	}
	// Sort ascending
	sorted := make([]int64, len(amounts))
	copy(sorted, amounts)
	for i := 0; i < len(sorted); i++ {
		for j := i + 1; j < len(sorted); j++ {
			if sorted[i] > sorted[j] {
				sorted[i], sorted[j] = sorted[j], sorted[i]
			}
		}
	}
	mid := len(sorted) / 2
	if len(sorted)%2 == 1 {
		return sorted[mid]
	}
	// Even length: integer midpoint rounded down, overflow-safe
	a := sorted[mid-1]
	b := sorted[mid]
	if a > b {
		a, b = b, a
	}
	return a + (b-a)/2
}

// selectQuote implements the quote selection hierarchy:
//  1. Token median (10 sales, ≤7 days fresh, ≥3 distinct buyers)
//  2. Collection median (10 sales, ≤7 days fresh, ≥3 distinct buyers)
//  3. Seed: 1 GNOT (freshness starts at first sale for that token, or realm init if unsold)
//  4. Block: no fresh reference available
func selectQuote(collectionID string, tokenID int) QuoteResult {
	now := runtime.Now().Unix()
	secondsPerDay := int64(60 * 60 * 24)

	// --- Tier 1: Token median ---
	tokenSales := latestN(salesForToken(collectionID, tokenID), maxSalesPerQuery)
	if len(tokenSales) >= maxSalesPerToken {
		latest := tokenSales[len(tokenSales)-1]
		freshnessDays := (now - latest.Timestamp) / secondsPerDay
		if freshnessDays <= staleDays && distinctBuyers(tokenSales) >= minDistinctBuyers {
			amounts := make([]int64, len(tokenSales))
			for i, s := range tokenSales {
				amounts[i] = s.Amount
			}
			return QuoteResult{
				Amount:        calculateMedian(amounts),
				Source:        "token",
				FreshnessDays: freshnessDays,
				Stale:         false,
				VeryStale:     false,
			}
		}
	}

	// --- Tier 2: Collection median ---
	collectionSales := latestN(salesForCollection(collectionID), maxSalesPerQuery)
	if len(collectionSales) >= maxSalesPerToken {
		latest := collectionSales[len(collectionSales)-1]
		freshnessDays := (now - latest.Timestamp) / secondsPerDay
		if freshnessDays <= staleDays && distinctBuyers(collectionSales) >= minDistinctBuyers {
			amounts := make([]int64, len(collectionSales))
			for i, s := range collectionSales {
				amounts[i] = s.Amount
			}
			return QuoteResult{
				Amount:        calculateMedian(amounts),
				Source:        "collection",
				FreshnessDays: freshnessDays,
				Stale:         false,
				VeryStale:     false,
			}
		}
	}

	// --- Tier 3: Seed (1 GNOT) ---
	// Per-token freshness: clock starts at first sale for this token, or realm init if unsold
	var firstSaleTime int64
	tokenAllSales := salesForToken(collectionID, tokenID)
	if len(tokenAllSales) > 0 {
		firstSaleTime = tokenAllSales[0].Timestamp
	} else {
		firstSaleTime = realmInitTime
	}
	seedFreshnessDays := (now - firstSaleTime) / secondsPerDay

	seedStale := seedFreshnessDays > staleDays
	seedVeryStale := seedFreshnessDays > veryStaleDays

	if !seedStale {
		return QuoteResult{
			Amount:        seedPriceUGNOT,
			Source:        "seed",
			FreshnessDays: seedFreshnessDays,
			Stale:         false,
			VeryStale:     false,
		}
	}

	// --- Tier 4: Block ---
	return QuoteResult{
		Amount:        0,
		Source:        "block",
		FreshnessDays: seedFreshnessDays,
		Stale:         true,
		VeryStale:     seedVeryStale,
	}
}

// GetQuote returns the current on-chain quote for a token.
func GetQuote(collectionID string, tokenID int) string {
	quote := selectQuote(collectionID, tokenID)
	return quote.Source + "|" + strconv.FormatInt(quote.Amount, 10) + "|" +
		strconv.FormatInt(quote.FreshnessDays, 10) + "|" + strconv.FormatBool(quote.Stale) + "|" +
		strconv.FormatBool(quote.VeryStale)
}

// GetSaleHistory returns recent sale records for a token as pipe-delimited records:
// amount|timestamp|buyer|seller|amount|timestamp|buyer|seller|...
// Records are ordered oldest first, bounded by the limit parameter.
func GetSaleHistory(collectionID string, tokenID int, limit int) string {
	if limit < 1 {
		limit = 1
	}
	if limit > 50 {
		limit = 50
	}

	tokenSales := salesForToken(collectionID, tokenID)
	if len(tokenSales) == 0 {
		return ""
	}

	// Take the last `limit` sales (most recent)
	start := len(tokenSales) - limit
	if start < 0 {
		start = 0
	}
	recent := tokenSales[start:]

	out := ""
	for i, s := range recent {
		if i > 0 {
			out += "|"
		}
		out += strconv.FormatInt(s.Amount, 10) + "|" +
			strconv.FormatInt(s.Timestamp, 10) + "|" +
			s.Buyer.String() + "|" +
			s.Seller.String()
	}
	return out
}

// --- Decode helpers for cross-realm call results ---

func decodeString(data string) string {
	return data
}

func decodeBool(data string) bool {
	return data == "true" || data == "1"
}

func decodeInt64(data string) int64 {
	if len(data) == 0 {
		return 0
	}
	n, _ := strconv.ParseInt(data, 10, 64)
	return n
}

var maxInt64 = int64(9223372036854775807)
