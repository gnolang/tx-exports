package nftplatform

import (
	"chain"
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

// ListToken escrows a token in the realm and records its asking price.
func ListToken(cur realm, tokenID uint64, price uint64) {
	caller := cur.Previous().Address()

	if price == 0 {
		panic("listing price must be greater than zero")
	}
	if _, listed := listings[tokenID]; listed {
		panic("token is already listed")
	}

	requireTokenOwner(tokenID, caller)

	if err := ledger.TransferFrom(caller, caller, cur.Address(), grcTokenID(tokenID)); err != nil {
		panic(err)
	}

	removeWalletToken(caller, tokenID)
	listings[tokenID] = price
	listingSellers[tokenID] = caller

	chain.Emit(
		"ListToken",
		"seller", caller.String(),
		"tokenID", tokenIDString(tokenID),
		"price", ufmt.Sprintf("%d", price),
	)
}

// CancelListing returns an escrowed token to its seller.
func CancelListing(cur realm, tokenID uint64) {
	caller := cur.Previous().Address()

	seller, listed := listingSellers[tokenID]
	if !listed {
		panic("token is not listed")
	}
	if seller != caller {
		panic("only the seller can cancel this listing")
	}

	if err := ledger.TransferFrom(cur.Address(), cur.Address(), caller, grcTokenID(tokenID)); err != nil {
		panic(err)
	}

	addWalletToken(caller, tokenID)
	delete(listings, tokenID)
	delete(listingSellers, tokenID)

	chain.Emit(
		"CancelListing",
		"seller", caller.String(),
		"tokenID", tokenIDString(tokenID),
	)
}

// BuyToken transfers an escrowed token to the buyer and pays the seller.
func BuyToken(cur realm, tokenID uint64) {
	caller := cur.Previous().Address()

	price, listed := listings[tokenID]
	if !listed {
		panic("token is not listed")
	}

	seller := listingSellers[tokenID]
	if seller == caller {
		panic("seller cannot buy their own listing")
	}
	if ugnotSent() != price {
		panic("buy requires exact payment of the listing price")
	}

	if err := ledger.TransferFrom(cur.Address(), cur.Address(), caller, grcTokenID(tokenID)); err != nil {
		panic(err)
	}

	addWalletToken(caller, tokenID)
	delete(listings, tokenID)
	delete(listingSellers, tokenID)

	sendUgnot(cur, seller, price)

	chain.Emit(
		"BuyToken",
		"buyer", caller.String(),
		"seller", seller.String(),
		"tokenID", tokenIDString(tokenID),
		"price", ufmt.Sprintf("%d", price),
	)
}

// --- Getters ---

func IsListed(tokenID uint64) bool {
	_, listed := listings[tokenID]
	return listed
}

func GetListingPrice(tokenID uint64) uint64 { return listings[tokenID] }

func GetListingSeller(tokenID uint64) address { return listingSellers[tokenID] }

// GetAllListingsWithPricesJSON returns listings sorted by token ID.
func GetAllListingsWithPricesJSON() string {
	ids := make([]uint64, 0, len(listings))
	for id := range listings {
		ids = append(ids, id)
	}
	ids = sortedUint64(ids)

	out := "["
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		out += "{\"tokenID\":" + strconv.FormatUint(id, 10) +
			",\"seller\":\"" + listingSellers[id].String() + "\"" +
			",\"price\":" + strconv.FormatUint(listings[id], 10) +
			",\"suggestedPrice\":" + strconv.FormatUint(CalculateSuggestedPrice(id), 10) + "}"
	}
	out += "]"
	return out
}

// GetMyListingsJSON returns the caller's active listings as a JSON array.
func GetMyListingsJSON(seller address) string {
	ids := []uint64{}
	for id, owner := range listingSellers {
		if owner == seller {
			ids = append(ids, id)
		}
	}
	ids = sortedUint64(ids)

	out := "["
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		out += "{\"tokenID\":" + strconv.FormatUint(id, 10) +
			",\"price\":" + strconv.FormatUint(listings[id], 10) +
			",\"suggestedPrice\":" + strconv.FormatUint(CalculateSuggestedPrice(id), 10) + "}"
	}
	out += "]"
	return out
}

// CalculateSuggestedPrice derives a reference price from rarity and golden status.
func CalculateSuggestedPrice(tokenID uint64) uint64 {
	rarityMult := uint64(100)
	if revealed {
		switch rarityForTrait(tokenTrait(tokenID)) {
		case "uncommon":
			rarityMult = 150
		case "rare":
			rarityMult = 200
		case "legendary":
			rarityMult = 300
		}
	}

	goldenMult := uint64(100)
	if isGoldenTicketID(tokenID) {
		goldenMult = 200
	}

	return mintPrice * rarityMult * goldenMult / 10000
}
