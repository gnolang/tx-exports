package nftmarketplace_02

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	defaultFeeMode  = "percent"
	defaultFeeValue = int64(250) // 2.5% in basis points
	maxFeePercent   = int64(5000) // 50% cap
	gnotDenom       = "ugnot"
)

var (
	listings    []*Listing
	feeMode     string = defaultFeeMode
	feeValue    int64  = defaultFeeValue
)

type Listing struct {
	CollectionID string
	TokenID      int
	Seller       address
	Price        int64
	ExpiresAt    int64
}

func findListing(collectionID string, tokenID int) *Listing {
	for _, l := range listings {
		if l.CollectionID == collectionID && l.TokenID == tokenID {
			return l
		}
	}
	return nil
}

func removeListing(listingsSlice []*Listing, toRemove *Listing) []*Listing {
	result := make([]*Listing, 0, len(listingsSlice))
	for _, l := range listingsSlice {
		if l.CollectionID == toRemove.CollectionID && l.TokenID == toRemove.TokenID {
			continue
		}
		result = append(result, l)
	}
	return result
}

func RegisterCollection(cur realm, collectionID string) {
	runtime.AssertOriginCall()
	if cur.Previous().Address() != admin {
		panic("only admin can register collections")
	}
}

func List(cur realm, collectionID string, tokenID int, price int64, expiresAt int64) {
	runtime.AssertOriginCall()
	seller := cur.Previous().Address()

	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != seller {
		panic("only the owner can list this NFT")
	}
	if findListing(collectionID, tokenID) != nil {
		panic("NFT is already listed on the market")
	}
	if price <= 0 {
		panic("listing price must be greater than zero")
	}

	marketAddr := cur.Address()
	if nft.Approved != marketAddr {
		panic("marketplace address is not approved to transfer this NFT")
	}

	listings = append(listings, &Listing{
		CollectionID: collectionID,
		TokenID:      tokenID,
		Seller:       seller,
		Price:        price,
		ExpiresAt:    expiresAt,
	})
}

func Cancel(cur realm, collectionID string, tokenID int) {
	runtime.AssertOriginCall()
	seller := cur.Previous().Address()

	listing := findListing(collectionID, tokenID)
	if listing == nil {
		panic("listing not found")
	}
	if listing.Seller != seller {
		panic("only the seller can cancel this listing")
	}

	listings = removeListing(listings, listing)
}

func Buy(cur realm, collectionID string, tokenID int, price int64) {
	runtime.AssertOriginCall()
	buyer := cur.Previous().Address()

	listing := findListing(collectionID, tokenID)
	if listing == nil {
		panic("listing not found")
	}
	if listing.Price != price {
		panic("incorrect price")
	}
	if buyer == listing.Seller {
		panic("buyer cannot be the seller")
	}

	nft := findNFTByCollectionAndID(collectionID, tokenID)
	if nft == nil {
		panic("NFT not found")
	}
	if nft.Owner != listing.Seller {
		panic("NFT ownership changed")
	}

	marketAddr := cur.Address()
	if nft.Approved != marketAddr {
		panic("marketplace approval revoked")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(gnotDenom) != price {
		panic("incorrect GNOT payment")
	}

	fee := calculateFee(price)
	sellerAmount := price - fee

	nft.Approved = address{}
	nft.Owner = buyer

	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		listing.Seller,
		chain.NewCoins(chain.NewCoin(gnotDenom, sellerAmount)),
	)

	if fee > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
			cur.Address(),
			admin,
			chain.NewCoins(chain.NewCoin(gnotDenom, fee)),
		)
	}

	listings = removeListing(listings, listing)
}

func SetFee(cur realm, mode string, value int64) {
	runtime.AssertOriginCall()
	if cur.Previous().Address() != admin {
		panic("only admin can set fee")
	}
	if mode != "flat" && mode != "percent" {
		panic("invalid fee mode")
	}
	if mode == "percent" && value > maxFeePercent {
		panic("fee percent exceeds cap")
	}
	feeMode = mode
	feeValue = value
}

func GetFee() string {
	return feeMode + "|" + strconv.FormatInt(feeValue, 10)
}

func EstimateFee(price int64) int64 {
	return calculateFee(price)
}

func calculateFee(price int64) int64 {
	if feeMode == "flat" {
		if feeValue > price {
			return price
		}
		return feeValue
	}
	return (price * feeValue) / 10000
}

func GetListingsPage(offset int, limit int) string {
	var parts []string
	count := 0
	for i, l := range listings {
		if i < offset {
			continue
		}
		if count >= limit {
			break
		}
		parts = append(parts,
			l.CollectionID,
			strconv.Itoa(l.TokenID),
			l.Seller.String(),
			strconv.FormatInt(l.Price, 10),
			strconv.FormatInt(l.ExpiresAt, 10),
		)
		count++
	}
	return strings.Join(parts, "|")
}
