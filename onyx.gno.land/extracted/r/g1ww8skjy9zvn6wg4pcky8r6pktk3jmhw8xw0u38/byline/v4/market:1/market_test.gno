package market

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

var (
	author1Addr = address("g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38")
	author2Addr = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	sellerAddr  = chain.PackageAddress("gno.land/r/test/market_seller")
	buyerAddr   = chain.PackageAddress("gno.land/r/test/market_buyer")
)

func hubRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub")
}

func marketRealmAddr() address {
	return chain.PackageAddress(MarketPkgPath)
}

func TestSecondaryMarketListBuyPerpetual2HopRoyaltyAndCancel(cur realm, t *testing.T) {
	resetMarket()

	// Setup 2-hop chain in hub: Post #1 (author1) <- Post #2 (author2, 10% cite)
	testing.SetRealm(testing.NewUserRealm(author1Addr))
	if hub.ResolveAddress(author1Addr) == "" {
		hub.RegisterProfile(cross(cur), "alice_mkt", "Alice", "Root author", "")
	}
	p1 := hub.PublishPost(cross(cur), "root-essay-mkt", "Root Essay", "Foundations", "Body root", "", 0, 10, "", 0)

	testing.SetRealm(testing.NewUserRealm(author2Addr))
	if hub.ResolveAddress(author2Addr) == "" {
		hub.RegisterProfile(cross(cur), "bob_mkt", "Bob", "Follow-up author", "")
	}
	p2 := hub.PublishPostWithCitations(cross(cur), "child-essay-mkt", "Child Essay", "Cites root", "Body child", "", 1_000_000, 10, "", 0, "1", 1000)

	// Seller collects Post #2 -> receives GRC721 edition tokenID
	testing.IssueCoins(sellerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 5_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(sellerAddr))
	bSend := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bSend.SendCoins(sellerAddr, hubRealmAddr(), chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	tokenID := hub.CollectPost(cross(cur), p2, "")
	if hub.OwnerOf(tokenID) != sellerAddr {
		t.Fatalf("expected seller to own token %d", tokenID)
	}
	_ = p1

	// Approve market realm and list for 2,000,000 ugnot
	mAddr := marketRealmAddr()
	testing.SetOriginSend(chain.Coins{})
	hub.Approve(cross(cur), mAddr, tokenID)
	ListEdition(cross(cur), tokenID, 2_000_000)
	if !strings.Contains(GetListingsJSON(), `"priceUgnot":2000000`) {
		t.Fatalf("listing missing in GetListingsJSON: %s", GetListingsJSON())
	}

	// Cancel & re-list check
	CancelListing(cross(cur), tokenID)
	if strings.Contains(GetListingsJSON(), `"priceUgnot":2000000`) {
		t.Fatalf("cancelled listing still present")
	}
	ListEdition(cross(cur), tokenID, 2_000_000)

	// Buyer purchases with excess payment (2,500,000 ugnot) -> 500,000 refunded, 90% seller (1,800,000), 10% royalty (200,000 -> 180,000 author2 + 20,000 author1)
	b := banker.NewReadonlyBanker()
	sellerBefore := b.GetCoin(sellerAddr, DefaultDenom)
	a1Before := b.GetCoin(author1Addr, DefaultDenom)
	a2Before := b.GetCoin(author2Addr, DefaultDenom)

	testing.IssueCoins(buyerAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 3_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 2_500_000)))
	testing.SetRealm(testing.NewUserRealm(buyerAddr))
	bBuyerSend := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bBuyerSend.SendCoins(buyerAddr, mAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2_500_000)))
	BuyEdition(cross(cur), tokenID)

	if hub.OwnerOf(tokenID) != buyerAddr {
		t.Fatalf("GRC721 ownership did not transfer to buyer")
	}
	if b.GetCoin(sellerAddr, DefaultDenom)-sellerBefore != 1_800_000 {
		t.Fatalf("expected seller +1,800,000, got %d", b.GetCoin(sellerAddr, DefaultDenom)-sellerBefore)
	}
	if b.GetCoin(author2Addr, DefaultDenom)-a2Before != 180_000 {
		t.Fatalf("expected author2 +180,000, got %d", b.GetCoin(author2Addr, DefaultDenom)-a2Before)
	}
	if b.GetCoin(author1Addr, DefaultDenom)-a1Before != 20_000 {
		t.Fatalf("expected cited author1 +20,000, got %d", b.GetCoin(author1Addr, DefaultDenom)-a1Before)
	}
	if b.GetCoin(mAddr, DefaultDenom) != 0 {
		t.Fatalf("expected 0 market realm custody, got %d", b.GetCoin(mAddr, DefaultDenom))
	}
	if !strings.Contains(GetMarketStatsJSON(), `"totalSales":1`) || !strings.Contains(Render(""), "Secondary Edition Market") {
		t.Fatalf("stats or render mismatch")
	}
}


func TestMarketUpdatePriceAndEscrowedOffers(cur realm, t *testing.T) {
	resetMarket()
	mktAddr := chain.PackageAddress(MarketPkgPath)

	// Bob approves market and lists a fresh edition so test is self-contained.
	testing.SetRealm(testing.NewUserRealm(author1Addr))
	if hub.ResolveAddress(author1Addr) == "" {
		hub.RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	}
	p := hub.PublishPost(cross(cur), "offer-test-essay", "Offer Test", "Sum", "Body.", "essay", 0, 10, "", 0)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(author2Addr))
	tid := hub.CollectPost(cross(cur), p, "")

	hub.Approve(cross(cur), mktAddr, tid)
	ListEdition(cross(cur), tid, 2_000_000)
	UpdateListingPrice(cross(cur), tid, 1_500_000)
	if !strings.Contains(GetListingsJSON(), `"priceUgnot":1500000`) {
		t.Fatalf("expected updated listing price 1500000")
	}

	// Dave makes offer #1 and cancels -> full refund
	daveAddr := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.IssueCoins(daveAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(daveAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(daveAddr, mktAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	o1 := MakeOffer(cross(cur), tid)
	if o1 != 1 || b.GetCoin(mktAddr, DefaultDenom) != 1_000_000 {
		t.Fatalf("expected escrowed offer #1")
	}
	testing.SetOriginSend(nil)
	CancelOffer(cross(cur), o1)
	if b.GetCoin(mktAddr, DefaultDenom) != 0 || b.GetCoin(daveAddr, DefaultDenom) != 1_000_000 {
		t.Fatalf("expected full refund on CancelOffer")
	}

	// Dave makes offer #2 for 1,000,000 ugnot; Bob accepts -> 90% Bob, 10% Alice, listing removed, 0 custody
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	b.SendCoins(daveAddr, mktAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	o2 := MakeOffer(cross(cur), tid)

	aliceBefore := b.GetCoin(author1Addr, DefaultDenom)
	bobBefore := b.GetCoin(author2Addr, DefaultDenom)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(author2Addr))
	AcceptOffer(cross(cur), o2)

	if hub.OwnerOf(tid) != daveAddr {
		t.Fatalf("expected Dave to own edition after AcceptOffer")
	}
	if b.GetCoin(author2Addr, DefaultDenom)-bobBefore != 900_000 {
		t.Fatalf("expected Bob 900,000 ugnot")
	}
	if b.GetCoin(author1Addr, DefaultDenom)-aliceBefore != 100_000 {
		t.Fatalf("expected Alice 100,000 ugnot royalty")
	}
	if b.GetCoin(mktAddr, DefaultDenom) != 0 {
		t.Fatalf("expected 0 idle balance in market after AcceptOffer")
	}
	if !strings.Contains(GetMarketStatsJSON(), `"activeListings":0`) {
		t.Fatalf("expected active listing to be cleared after AcceptOffer")
	}
}


func TestMarketPostWideOffersAndSaleHistory(cur realm, t *testing.T) {
	resetMarket()
	mktAddr := chain.PackageAddress(MarketPkgPath)

	testing.SetRealm(testing.NewUserRealm(author1Addr))
	if hub.ResolveAddress(author1Addr) == "" {
		hub.RegisterProfile(cross(cur), "clara", "Clara", "Bio", "")
	}
	p := hub.PublishPost(cross(cur), "floor-offer-essay", "Floor Offer Essay", "Sum", "Body.", "essay", 0, 10, "", 0)
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(author2Addr))
	tid := hub.CollectPost(cross(cur), p, "")

	daveAddr := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	testing.IssueCoins(daveAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 2_000_000)))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	testing.SetRealm(testing.NewUserRealm(daveAddr))
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(daveAddr, mktAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))

	po1 := MakePostOffer(cross(cur), p)
	testing.SetOriginSend(nil)
	CancelPostOffer(cross(cur), po1)
	if b.GetCoin(mktAddr, DefaultDenom) != 0 {
		t.Fatalf("expected 0 market custody after CancelPostOffer")
	}

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	b.SendCoins(daveAddr, mktAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, 1_000_000)))
	po2 := MakePostOffer(cross(cur), p)

	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(author2Addr))
	hub.Approve(cross(cur), mktAddr, tid)
	AcceptPostOffer(cross(cur), po2, tid)

	if hub.OwnerOf(tid) != daveAddr {
		t.Fatalf("expected dave to own token after AcceptPostOffer")
	}
	if b.GetCoin(mktAddr, DefaultDenom) != 0 {
		t.Fatalf("expected 0 market custody after AcceptPostOffer")
	}
	hist := GetSaleHistoryJSON(p, 10)
	if !strings.Contains(hist, `"kind":"post_offer"`) || !strings.Contains(hist, `"royaltyUgnot":100000`) {
		t.Fatalf("expected post_offer in GetSaleHistoryJSON: %s", hist)
	}
}
