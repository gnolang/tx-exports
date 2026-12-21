package shop

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/akkadia/beta/accesscontrol"
	"gno.land/r/akkadia/beta/admin"
	"gno.land/r/akkadia/beta/v1/equipment"
)

func BuyEquipment(cur realm, currency string, definitionID uint32, expectedUnitPrice int64) uint64 {
	buyer := accesscontrol.MustGetUserCaller(0, cur)
	if paused {
		panic("shop is paused")
	}
	price := GetPrice(currency, "equipment", definitionID)
	if price == 0 {
		panic("not for sale")
	}
	if price != expectedUnitPrice {
		panic("unit price changed")
	}
	fee := purchaseFee
	required := fee
	if currency == nativeCurrency {
		if price > 9223372036854775807-fee {
			panic("payment amount overflow")
		}
		required += price
	}
	if required == 0 {
		assertNoCoins()
	} else {
		coins := unsafe.OriginSend()
		if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount != required {
			panic("exact payment required")
		}
	}
	if currency != nativeCurrency {
		knownToken(currency).transferFrom(cross(cur), buyer, cur.Address(), price)
	}
	tokenID := equipment.MintFromRealm(cross(cur), buyer, definitionID)
	chain.Emit("EquipmentPurchased", "buyer", buyer.String(), "currency", currency,
		"definitionId", strconv.FormatUint(uint64(definitionID), 10), "unitPrice", strconv.FormatInt(price, 10),
		"purchaseFeeUgnot", strconv.FormatInt(fee, 10), "tokenId", strconv.FormatUint(tokenID, 10))
	return tokenID
}

func assertNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("attached coins not allowed")
	}
}

func assertAdmin(_ int, rlm realm) address {
	caller := accesscontrol.MustGetUserCaller(0, rlm)
	if !admin.IsAdmin(caller) {
		panic("admin access required")
	}
	assertNoCoins()
	return caller
}

func Withdraw(cur realm, currency string, amount int64) {
	assertAdmin(0, cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	collector := admin.GetFeeCollector()
	if currency == nativeCurrency {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), collector, chain.Coins{{"ugnot", amount}})
		return
	}
	// Delisting stops new sales without locking existing proceeds.
	knownToken(currency).transfer(cross(cur), collector, amount)
}
