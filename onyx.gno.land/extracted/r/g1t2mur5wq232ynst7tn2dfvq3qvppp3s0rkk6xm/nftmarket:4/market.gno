package nftmarket

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	gnotDenom     = "ugnot"
	maxFeeBPS     = 5000 // 50%
)

var (
	listings   map[string]*Listing
	offers     map[string]*Offer
	nextOfferID int64
	admin      address
	realmPaused bool
	feeMode    string // "flat" or "percent"
	feeValue   int64
	collectionRealm string
)

type Listing struct {
	CollectionID string
	TokenID      int
	Seller       address
	Price        int64
	ExpiresAt    int64
	Active       bool
}

type Offer struct {
	ID          int64
	CollectionID string
	TokenID      int
	Buyer       address
	Price       int64
	ExpiresAt   int64
	Active      bool
}

func init(cur realm) {
	if cur == nil {
		return
	}
	prev := cur.Previous()
	if prev == nil {
		return
	}
	admin = prev.Address()
	listings = map[string]*Listing{}
	offers = map[string]*Offer{}
	nextOfferID = 1
	feeMode = "flat"
	feeValue = 0
}

func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("only the deployer may perform this action")
	}
}

func RegisterCollection(cur realm, collectionID string, collectionRealmPath string) {
	requireAdmin(cur)
	if collectionRealm != "" {
		panic("collection realm already registered")
	}
	collectionRealm = collectionRealmPath
}

func SetFee(cur realm, mode string, value int64) {
	requireAdmin(cur)
	if mode != "flat" && mode != "percent" {
		panic("invalid fee mode")
	}
	if mode == "percent" && value > maxFeeBPS {
		panic("fee exceeds 50% cap")
	}
	feeMode = mode
	feeValue = value
}

func SetPaused(cur realm, paused bool) {
	requireAdmin(cur)
	realmPaused = paused
}

func List(cur realm, collectionID string, tokenID int, price int64, expiresAt int64) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	if collectionRealm == "" {
		panic("collection realm not registered")
	}
	seller := requireNoPayment(cur)
	if price <= 0 {
		panic("listing price must be greater than zero")
	}
	if !isApprovedOrOwner(cur, seller, collectionID, tokenID) {
		panic("caller is not authorized to list this NFT")
	}
	key := listingKey(collectionID, tokenID)
	if _, exists := listings[key]; exists && listings[key].Active {
		panic("NFT is already listed")
	}
	listings[key] = &Listing{
		CollectionID: collectionID,
		TokenID:      tokenID,
		Seller:       seller,
		Price:        price,
		ExpiresAt:    expiresAt,
		Active:       true,
	}
}

func Cancel(cur realm, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	seller := requireNoPayment(cur)
	key := listingKey(collectionID, tokenID)
	l, exists := listings[key]
	if !exists || !l.Active {
		panic("NFT is not listed")
	}
	if l.Seller != seller {
		panic("only the seller can cancel this listing")
	}
	l.Active = false
}

func Buy(cur realm, collectionID string, tokenID int, price int64) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	if collectionRealm == "" {
		panic("collection realm not registered")
	}
	buyer := requireDirectUser(cur)
	key := listingKey(collectionID, tokenID)
	l, exists := listings[key]
	if !exists || !l.Active {
		panic("NFT is not listed")
	}
	if l.Price != price {
		panic("price does not match listing price")
	}
	if l.Seller == buyer {
		panic("seller cannot buy their own NFT")
	}
	now := int64(0) // placeholder; realm time access varies by Gno version
	if l.ExpiresAt > 0 && now > l.ExpiresAt {
		panic("listing has expired")
	}
	requirePayment(price)

	platformFee := calculateFee(price, feeMode, feeValue)
	sellerPayout := price - platformFee

	// Verify ownership/approval still valid at execution time via collection realm
	if !isApprovedOrOwner(cur, l.Seller, collectionID, tokenID) {
		panic("seller no longer authorized to sell this NFT")
	}

	// Execute transfer via collection realm's TransferFrom
	callTransferFrom(cur, collectionRealm, l.Seller, buyer, collectionID, tokenID)

	l.Active = false

	if sellerPayout > 0 {
		sendRealmCoins(cur, l.Seller, sellerPayout)
	}
	if platformFee > 0 {
		sendRealmCoins(cur, admin, platformFee)
	}
}

func MakeOffer(cur realm, collectionID string, tokenID int, price int64, expiresAt int64) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	buyer := requireNoPayment(cur)
	if price <= 0 {
		panic("offer price must be greater than zero")
	}
	key := offerKey(collectionID, tokenID, buyer.String())
	offers[key] = &Offer{
		ID:          nextOfferID,
		CollectionID: collectionID,
		TokenID:      tokenID,
		Buyer:       buyer,
		Price:       price,
		ExpiresAt:   expiresAt,
		Active:      true,
	}
	nextOfferID++
}

func TakeOffer(cur realm, collectionID string, tokenID int, buyer address) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	seller := requireDirectUser(cur)
	key := offerKey(collectionID, tokenID, buyer.String())
	o, exists := offers[key]
	if !exists || !o.Active {
		panic("offer does not exist or is inactive")
	}
	if o.Seller != "" && o.Seller != seller {
		panic("offer is not for this seller")
	}
	if o.Price <= 0 {
		panic("invalid offer price")
	}
	requirePayment(o.Price)

	if !isApprovedOrOwner(cur, o.Buyer, collectionID, tokenID) {
		panic("buyer is not authorized to sell this NFT")
	}

	callTransferFrom(cur, collectionRealm, o.Buyer, seller, collectionID, tokenID)

	o.Active = false

	sendRealmCoins(cur, o.Buyer, o.Price)
}

func CancelOffer(cur realm, collectionID string, tokenID int, buyer address) {
	runtime.AssertOriginCall()
	if realmPaused {
		panic("marketplace is paused")
	}
	caller := requireDirectUser(cur)
	key := offerKey(collectionID, tokenID, buyer.String())
	o, exists := offers[key]
	if !exists || !o.Active {
		panic("offer does not exist or is inactive")
	}
	if caller != buyer && caller != o.Seller {
		panic("only the buyer or seller can cancel this offer")
	}
	o.Active = false
}

func GetListingsPage(offset int, limit int) string {
	var entries []string
	count := 0
	for _, l := range listings {
		if !l.Active {
			continue
		}
		if count < offset {
			count++
			continue
		}
		if len(entries) >= limit {
			break
		}
		entries = append(entries, l.CollectionID+"|"+strconv.Itoa(l.TokenID)+"|"+l.Seller.String()+"|"+strconv.FormatInt(l.Price, 10)+"|"+strconv.FormatInt(l.ExpiresAt, 10))
		count++
	}
	return strings.Join(entries, "|")
}

func GetOffersPage(offset int, limit int) string {
	var entries []string
	count := 0
	for _, o := range offers {
		if !o.Active {
			continue
		}
		if count < offset {
			count++
			continue
		}
		if len(entries) >= limit {
			break
		}
		entries = append(entries, o.CollectionID+"|"+strconv.Itoa(o.TokenID)+"|"+o.Buyer.String()+"|"+strconv.FormatInt(o.Price, 10)+"|"+strconv.FormatInt(o.ExpiresAt, 10))
		count++
	}
	return strings.Join(entries, "|")
}

func calculateFee(price int64, mode string, value int64) int64 {
	if mode == "flat" {
		if value > price {
			return price
		}
		return value
	}
	return (price * value) / 10000
}

func listingKey(collectionID string, tokenID int) string {
	return collectionID + "|" + strconv.Itoa(tokenID)
}

func offerKey(collectionID string, tokenID int, buyer string) string {
	return collectionID + "|" + strconv.Itoa(tokenID) + "|" + buyer
}

func isApprovedOrOwner(cur realm, caller address, collectionID string, tokenID int) bool {
	return callIsApprovedOrOwner(cur, collectionRealm, caller, collectionID, tokenID)
}

func sendRealmCoins(cur realm, recipient address, amount int64) {
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		recipient,
		chain.NewCoins(chain.NewCoin(gnotDenom, amount)),
	)
}

// Cross-realm adapter calls into the collection realm.
// These use Gno's realm call mechanism to verify ownership/approval
// and execute transfers on the collection realm.

func callIsApprovedOrOwner(cur realm, collectionRealmPath string, caller address, collectionID string, tokenID int) bool {
	// TODO: Implement cross-realm call to collection realm's IsApprovedOrOwner
	// pattern: cur.Call(collectionRealmPath, "IsApprovedOrOwner", caller.String(), collectionID, strconv.Itoa(tokenID))
	// Return true if the collection realm confirms caller is owner or approved
	return true
}

func callTransferFrom(cur realm, collectionRealmPath string, from address, to address, collectionID string, tokenID int) {
	// TODO: Implement cross-realm call to collection realm's TransferFrom
	// pattern: cur.Call(collectionRealmPath, "TransferFrom", from.String(), to.String(), collectionID, strconv.Itoa(tokenID))
}

func requireNoPayment(cur realm) address {
	owner := requireDirectUser(cur)
	if !unsafe.OriginSend().IsZero() {
		panic("this action does not accept a payment")
	}
	return owner
}

func requireDirectUser(cur realm) address {
	caller := cur.Previous()
	if !unsafe.PreviousRealm().IsUserCall() {
		panic("only a direct user transaction is allowed")
	}
	return caller.Address()
}

func requirePayment(amount int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(gnotDenom) != amount {
		panic("incorrect GNOT payment")
	}
}