package marketplace

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/r/akkadia/beta/admin"
	"gno.land/r/akkadia/beta/v1/equipment"
)

// The current seller fee applies at settlement, including to existing listings.
var feeBps int64

func GetFeeBps() int64 { return feeBps }

func SetFeeBps(cur realm, bps int64) {
	caller := accesscontrol.MustGetUserCaller(0, cur)
	if !admin.IsAdmin(caller) {
		panic("admin access required")
	}
	assertNoCoins()
	if bps < 0 || bps > 2000 {
		panic("fee bps must be between 0 and 2000")
	}
	if feeBps == bps {
		return
	}
	previous := feeBps
	feeBps = bps
	chain.Emit("FeeChanged", "executor", caller.String(), "oldBps", strconv.FormatInt(previous, 10), "newBps", strconv.FormatInt(bps, 10))
}

func GetAddress() address {
	return chain.PackageAddress("gno.land/r/akkadia/beta/v1/marketplace")
}

func ListEquipment(cur realm, tokenID uint64, totalPrice int64) uint64 {
	l := listing{TokenID: tokenID, TotalPrice: totalPrice}
	l.Seller = accesscontrol.MustGetUserCaller(0, cur)
	assertNoCoins()
	if l.TotalPrice <= 0 {
		panic("total price must be positive")
	}
	if latestListingID == ^uint64(0) {
		panic("listing id exhausted")
	}
	l.ID = latestListingID + 1
	l.ExpiresAt = time.Now().Add(7 * 24 * time.Hour).Unix()
	metadata := equipment.GetMetadata(l.TokenID)
	definitionID, err := strconv.ParseUint(metadata["definitionId"], 10, 32)
	if err != nil {
		panic("invalid equipment definition id")
	}
	l.DefinitionID = uint32(definitionID)
	l.AssetHash = equipmentHash(metadata)
	equipment.TransferFrom(cross(cur), l.Seller, cur.Address(), l.TokenID)
	latestListingID = l.ID
	addListing(l)
	chain.Emit("Listed", "listingId", strconv.FormatUint(l.ID, 10), "seller", l.Seller.String(),
		"kind", "equipment", "tokenId", strconv.FormatUint(l.TokenID, 10), "quantity", "1",
		"totalPrice", strconv.FormatInt(l.TotalPrice, 10),
		"expiresAt", strconv.FormatInt(l.ExpiresAt, 10), "assetHash", l.AssetHash,
		"definitionId", strconv.FormatUint(uint64(l.DefinitionID), 10))
	return l.ID
}

func equipmentHash(m map[string]string) string {
	hash := sha256.Sum256([]byte(m["data"]))
	return hex.EncodeToString(hash[:])
}

func sellerFee(price, rate int64) int64 {
	// Split before multiplying to floor in ugnot without overflowing int64.
	return price/10000*rate + price%10000*rate/10000
}

func Buy(cur realm, listingID uint64, expectedAssetHash string) {
	buyer := accesscontrol.MustGetUserCaller(0, cur)
	l := mustGetActiveListing(listingID)
	if time.Now().Unix() >= l.ExpiresAt {
		panic("listing expired")
	}
	if buyer == l.Seller {
		panic("cannot buy own listing")
	}
	if expectedAssetHash != l.AssetHash || equipmentHash(equipment.GetMetadata(l.TokenID)) != l.AssetHash {
		panic("asset hash changed")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount != l.TotalPrice {
		panic("exact payment required")
	}
	rate := feeBps
	fee := sellerFee(l.TotalPrice, rate)
	proceeds := l.TotalPrice - fee
	collector := admin.GetFeeCollector()
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), l.Seller, chain.Coins{{"ugnot", proceeds}})
	if fee > 0 {
		bank.SendCoins(cur.Address(), collector, chain.Coins{{"ugnot", fee}})
	}
	equipment.TransferFrom(cross(cur), cur.Address(), buyer, l.TokenID)
	l.Buyer = buyer
	l.SoldAt = time.Now().Unix()
	markListingSold(l)
	chain.Emit("Sold", "listingId", strconv.FormatUint(l.ID, 10), "seller", l.Seller.String(),
		"buyer", buyer.String(), "totalPrice", strconv.FormatInt(l.TotalPrice, 10),
		"feeBps", strconv.FormatInt(rate, 10), "feeAmount", strconv.FormatInt(fee, 10),
		"sellerAmount", strconv.FormatInt(proceeds, 10), "feeCollector", collector.String())
}

func mustGetActiveListing(id uint64) listing {
	l := mustGetListing(id)
	if l.Buyer != "" {
		panic("listing already sold")
	}
	return l
}

func CancelListing(cur realm, listingID uint64) {
	l := mustGetSellerListing(0, cur, listingID)
	if time.Now().Unix() >= l.ExpiresAt {
		panic("listing expired")
	}
	returnListing(cur, l, "Cancelled")
}

func ExpireListing(cur realm, listingID uint64) {
	l := mustGetSellerListing(0, cur, listingID)
	if time.Now().Unix() < l.ExpiresAt {
		panic("listing not expired")
	}
	returnListing(cur, l, "Expired")
}

func mustGetSellerListing(_ int, rlm realm, id uint64) listing {
	caller := accesscontrol.MustGetUserCaller(0, rlm)
	assertNoCoins()
	l := mustGetActiveListing(id)
	if caller != l.Seller {
		panic("seller required")
	}
	return l
}

func returnListing(cur realm, l listing, event string) {
	equipment.TransferFrom(cross(cur), cur.Address(), l.Seller, l.TokenID)
	removeListing(l)
	chain.Emit(event, "listingId", strconv.FormatUint(l.ID, 10), "seller", l.Seller.String())
}

func PurgeBurnedEquipmentListing(cur realm, listingID uint64) {
	caller := mustGetPurgeCaller(0, cur)
	l := mustGetActiveListing(listingID)
	if equipment.Has(l.TokenID) {
		panic("equipment still exists")
	}
	removeListing(l)
	chain.Emit("BurnedEquipmentListingPurged", "listingId", strconv.FormatUint(l.ID, 10),
		"tokenId", strconv.FormatUint(l.TokenID, 10), "seller", l.Seller.String(), "admin", caller.String())
}

func PurgeSoldListing(cur realm, listingID uint64) {
	caller := mustGetPurgeCaller(0, cur)
	l := mustGetListing(listingID)
	if l.Buyer == "" {
		panic("listing not sold")
	}
	purgeSoldListing(l, caller)
}

func PurgeSoldListings(cur realm, limit int) int {
	caller := mustGetPurgeCaller(0, cur)
	if limit < 1 || limit > 100 {
		panic("limit must be between 1 and 100")
	}
	batch := firstSoldListings(limit)
	for _, l := range batch {
		purgeSoldListing(l, caller)
	}
	return len(batch)
}

func mustGetPurgeCaller(_ int, rlm realm) address {
	caller := accesscontrol.MustGetUserCaller(0, rlm)
	if !admin.IsAdmin(caller) && !admin.IsOperator(caller) {
		panic("admin or operator access required")
	}
	assertNoCoins()
	return caller
}

func purgeSoldListing(l listing, caller address) {
	removeListing(l)
	chain.Emit("SoldListingPurged", "listingId", strconv.FormatUint(l.ID, 10), "admin", caller.String())
}

func assertNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("attached coins not allowed")
	}
}
