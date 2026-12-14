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
