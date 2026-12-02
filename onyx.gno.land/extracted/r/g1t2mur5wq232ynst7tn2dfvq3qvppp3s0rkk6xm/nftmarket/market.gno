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
	gnotDenom        = "ugnot"
	maxListingPrice  = int64(9000000000000000000)
	maxListingsPage  = 100
	maxFeeBPS        = 5000 // 50%
	maxExpireSeconds = 7776000 // 90 days
)

var (
	listings       []*Listing
	nextListingID  = 1
	admin          address
	paused         bool
	feeMode        string // "flat" or "percent"
	feeValue       int64
	collectionRealm string
)

type Listing struct {
	ID           int
	CollectionID string
	TokenID      int
	Seller       address
	Price        int64
	ExpiresAt    int64
	CreatedAt    int64
}

func init(cur realm) {
	admin = cur.Previous().Address()
	paused = false
	feeMode = "flat"
	feeValue = 0
	collectionRealm = ""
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

func SetCollectionRealm(cur realm, realmPath string) {
	requireAdmin(cur)
	collectionRealm = realmPath
	chain.Emit("CollectionRealmSet", "realm", realmPath)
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

func List(cur realm, collectionID string, tokenID int, price int64, expiresAt int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	seller := requireNoPayment(cur)

	owner := callOwnerOf(collectionID, tokenID)
	if owner != seller {
		panic(errPrefix + " unauthorized: caller is not the owner of this token")
	}

	requirePositiveAmount(price, "listing price")
	if price > maxListingPrice {
		panic(errPrefix + " invalid amount: listing price exceeds maximum allowed")
	}

	now := runtime.Now().Unix()
	if expiresAt <= now {
		panic(errPrefix + " invalid expiry: expiresAt must be in the future")
	}
	if expiresAt-now > maxExpireSeconds {
		panic(errPrefix + " invalid expiry: expiresAt must be within 90 days")
	}

	listings = removeListingByToken(collectionID, tokenID)

	listing := &Listing{
		ID:           nextListingID,
		CollectionID: collectionID,
		TokenID:      tokenID,
		Seller:       seller,
		Price:        price,
		ExpiresAt:    expiresAt,
		CreatedAt:    now,
	}
	listings = append(listings, listing)
	nextListingID++

	chain.Emit("Listed", "listing", strconv.Itoa(listing.ID), "collection", collectionID, "token", strconv.Itoa(tokenID),
		"seller", seller.String(), "price", strconv.FormatInt(price, 10), "currency", gnotDenom,
		"expires_at", strconv.FormatInt(expiresAt, 10))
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

func Buy(cur realm, collectionID string, tokenID int, price int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	buyer := requireDirectUser(cur)

	listing := findListingByToken(collectionID, tokenID)
	if listing == nil {
		panic(errPrefix + " not found: no active listing for token #" + strconv.Itoa(tokenID))
	}
	if listing.Price != price {
		panic(errPrefix + " invalid price: price does not match listing price")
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
			" but listing price is " + strconv.FormatInt(price, 10) + " " + gnotDenom)
	}

	fee := calculateFee(price)
	royalty := callGetRoyaltyBPS(tokenID)
	royaltyAmount := safeRoyalty(price, royalty)
	sellerAmount := price - fee - royaltyAmount
	excess := sentAmount - price

	listings = removeListing(listing.ID)

	callTransferFrom(cur, listing.Seller, buyer, collectionID, tokenID)

	if fee > 0 {
		sendRealmCoins(cur, admin, fee)
	}
	if royaltyAmount > 0 {
		creator := callGetCreator(tokenID)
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
		"sent", strconv.FormatInt(sentAmount, 10), "refunded", strconv.FormatInt(excess, 10))
}

// --- Read functions ---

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
			strconv.FormatInt(l.Price, 10) + "|" + strconv.FormatInt(l.ExpiresAt, 10)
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

// --- Cross-realm calls to collection realm ---

func callOwnerOf(collectionID string, tokenID int) address {
	if collectionRealm == "" {
		panic(errPrefix + " misconfigured: collection realm not set")
	}
	ret := chain.Call(collectionRealm, "OwnerOf", tokenID)
	return address(decodeString(ret))
}

func callIsApprovedOrOwner(cur realm, caller address, collectionID string, tokenID int) bool {
	if collectionRealm == "" {
		panic(errPrefix + " misconfigured: collection realm not set")
	}
	ret := chain.Call(collectionRealm, "IsApprovedOrOwner", cur, caller, tokenID)
	return decodeBool(ret)
}

func callTransferFrom(cur realm, from, to address, collectionID string, tokenID int) {
	if collectionRealm == "" {
		panic(errPrefix + " misconfigured: collection realm not set")
	}
	chain.Call(collectionRealm, "TransferFrom", cur, from, to, tokenID)
}

func callGetRoyaltyBPS(tokenID int) int64 {
	if collectionRealm == "" {
		panic(errPrefix + " misconfigured: collection realm not set")
	}
	ret := chain.Call(collectionRealm, "GetRoyaltyBPS", tokenID)
	return decodeInt64(ret)
}

func callGetCreator(tokenID int) address {
	if collectionRealm == "" {
		panic(errPrefix + " misconfigured: collection realm not set")
	}
	ret := chain.Call(collectionRealm, "GetCreator", tokenID)
	return address(decodeString(ret))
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
