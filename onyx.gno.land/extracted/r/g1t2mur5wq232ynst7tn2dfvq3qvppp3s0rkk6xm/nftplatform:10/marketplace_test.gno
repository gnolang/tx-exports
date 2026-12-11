package nftplatform

import (
	"testing"
)

const testListPrice uint64 = 12000000

func mintOneAsAlice(cur realm, t *testing.T) uint64 {
	testing.SetRealm(testing.NewUserRealm(testAlice))
	return mintAs(cur, t)
}

func TestMarketplaceListCancel(cur realm, t *testing.T) {
	resetContract(cur, t)
	id := mintOneAsAlice(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	ListToken(cross(cur), id, testListPrice)

	if !IsListed(id) {
		t.Fatalf("expected token listed")
	}
	if GetListingPrice(id) != testListPrice {
		t.Fatalf("listing price mismatch")
	}
	if hasWalletToken(testAlice, id) {
		t.Fatalf("escrowed token should not be in seller wallet index")
	}
	if tokenOwnerAddress(id) != realmAddress() {
		t.Fatalf("escrowed token should be owned by the realm")
	}

	testing.SetRealm(testing.NewUserRealm(testBob))
	mustPanic(t, "non-seller cancel", func() { CancelListing(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(testAlice))
	CancelListing(cross(cur), id)

	if IsListed(id) {
		t.Fatalf("expected listing removed")
	}
	if !hasWalletToken(testAlice, id) {
		t.Fatalf("expected token restored to seller wallet index")
	}
	if tokenOwnerAddress(id) != testAlice {
		t.Fatalf("expected token returned to seller")
	}
}

func TestMarketplaceBuy(cur realm, t *testing.T) {
	resetContract(cur, t)
	id := mintOneAsAlice(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	ListToken(cross(cur), id, testListPrice)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "seller buys own listing", func() { BuyToken(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(testBob))
	payUgnot(testListPrice - 1)
	fundRealm(cur, testListPrice-1)
	mustPanic(t, "wrong payment", func() { BuyToken(cross(cur), id) })

	before := ugnotBalanceOf(cur, testAlice)

	testing.SetRealm(testing.NewUserRealm(testBob))
	payUgnot(testListPrice)
	fundRealm(cur, testListPrice)
	BuyToken(cross(cur), id)

	if IsListed(id) {
		t.Fatalf("listing should be removed after purchase")
	}
	if tokenOwnerAddress(id) != testBob {
		t.Fatalf("expected buyer to own token")
	}
	if !hasWalletToken(testBob, id) {
		t.Fatalf("expected buyer wallet index updated")
	}
	after := ugnotBalanceOf(cur, testAlice)
	if after-before != int64(testListPrice) {
		t.Fatalf("seller payment: expected %d got %d", testListPrice, after-before)
	}

	testing.SetRealm(testing.NewUserRealm(testBob))
	payUgnot(testListPrice)
	mustPanic(t, "buy delisted token", func() { BuyToken(cross(cur), id) })
}

func TestMarketplaceNonOwnerCannotList(cur realm, t *testing.T) {
	resetContract(cur, t)
	mintOneAsAlice(cur, t)

	testing.SetRealm(testing.NewUserRealm(testBob))
	mustPanic(t, "non-owner list", func() { ListToken(cross(cur), 1, testListPrice) })
}

func TestMarketplacePriceMustBePositive(cur realm, t *testing.T) {
	resetContract(cur, t)
	mintOneAsAlice(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "zero price", func() { ListToken(cross(cur), 1, 0) })
}

func TestMarketplaceDoubleListPanics(cur realm, t *testing.T) {
	resetContract(cur, t)
	mintOneAsAlice(cur, t)

	testing.SetRealm(testing.NewUserRealm(testAlice))
	ListToken(cross(cur), 1, testListPrice)
	testing.SetRealm(testing.NewUserRealm(testAlice))
	mustPanic(t, "double list", func() { ListToken(cross(cur), 1, testListPrice) })
}
