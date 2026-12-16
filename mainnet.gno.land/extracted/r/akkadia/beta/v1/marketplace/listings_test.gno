package marketplace

import (
	"chain"
	"testing"
	"time"

	"gno.land/p/nt/uassert/v0"
	"gno.land/r/akkadia/beta/v1/equipment"
)

func TestBuyableListingPages(cur realm, t *testing.T) {
	setupMarket(cur)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	var tokens []uint64
	for _, definition := range []uint32{80, 80, 80, 800, 80, 80} {
		tokens = append(tokens, equipment.Mint(cross(cur), seller, definition, "{}"))
	}
	testing.SetRealm(testing.NewUserRealm(seller))
	equipment.SetApprovalForAll(cross(cur), GetAddress(), true)

	// IDs 1 and 2 expire together. The remaining offers are listed a day later.
	ListEquipment(cross(cur), tokens[0], 1)
	ListEquipment(cross(cur), fixtureTokens[0], 1)
	ctx := testing.GetContext()
	deadline := ctx.Time.Add(7 * 24 * time.Hour)
	ctx.Time = ctx.Time.Add(24 * time.Hour)
	testing.SetContext(ctx)
	ListEquipment(cross(cur), tokens[1], 1)
	ListEquipment(cross(cur), fixtureTokens[1], 1)
	ListEquipment(cross(cur), tokens[2], 1)
	ListEquipment(cross(cur), tokens[3], 1)
	ListEquipment(cross(cur), tokens[4], 1)
	sold := ListEquipment(cross(cur), tokens[5], 1)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(GetAddress(), chain.Coins{{"ugnot", 1}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	Buy(cross(cur), sold, GetListing(sold)["assetHash"])
	testing.SetOriginSend(chain.Coins{})

	ctx.Time = deadline.Add(-time.Second)
	testing.SetContext(ctx)
	uassert.Equal(t, 7, ListBuyableListings("oldest", 0, 1).Total)
	ctx.Time = deadline
	testing.SetContext(ctx)
	for _, tc := range []struct {
		page  Page
		total int
		ids   []string
	}{
		{ListBuyableListings("oldest", 0, 2), 5, []string{"3", "4"}},
		{ListBuyableListings("latest", 0, 2), 5, []string{"7", "6"}},
		{ListBuyableListings("latest", 2, 2), 5, []string{"5", "4"}},
		{ListBuyableListings("latest", 4, 2), 5, []string{"3"}},
		{ListBuyableEquipmentByDefinition(80, "oldest", 0, 100), 3, []string{"3", "5", "7"}},
		{ListBuyableEquipmentByDefinition(80, "latest", 0, 100), 3, []string{"7", "5", "3"}},
		{ListBuyableEquipmentByDefinition(80, "latest", 0, 1), 3, []string{"7"}},
		{ListBuyableEquipmentByDefinition(80, "latest", 9223372036854775807, 100), 3, []string{}},
		{ListBuyableEquipmentByDefinition(8, "latest", 0, 100), 0, []string{}},
	} {
		uassert.Equal(t, tc.total, tc.page.Total)
		uassert.Equal(t, len(tc.ids), len(tc.page.Rows))
		for i, id := range tc.ids {
			uassert.Equal(t, id, tc.page.Rows[i]["listingId"])
		}
	}
	uassert.Equal(t, 7, ListListings(0, 1).Total)
	uassert.Equal(t, 4, ListEquipmentByDefinition(80, 0, 1).Total)
	uassert.Equal(t, 2, ListExpiredListingsBySeller(seller, 0, 2).Total)
	uassert.PanicsWithMessage(t, cur, "invalid listing order", func() { ListBuyableListings("new", 0, 10) })
	uassert.PanicsWithMessage(t, cur, "invalid listing range", func() { ListBuyableEquipmentByDefinition(80, "latest", -1, 10) })
	ctx.Time = deadline.Add(24 * time.Hour)
	testing.SetContext(ctx)
	uassert.Equal(t, 0, ListBuyableListings("latest", 0, 100).Total)
	uassert.Equal(t, 0, ListBuyableEquipmentByDefinition(80, "oldest", 0, 100).Total)
}

func TestListBurnedEquipmentListings(cur realm, t *testing.T) {
	setupMarket(cur)
	empty := ListBurnedEquipmentListings("", 100)
	uassert.Equal(t, "", empty.NextCursor)
	uassert.Equal(t, 0, len(empty.Rows))
	for _, limit := range []int{0, 101} {
		uassert.PanicsWithMessage(t, cur, "limit must be between 1 and 100", func() { ListBurnedEquipmentListings("", limit) })
	}
	for _, cursor := range []string{"0", "01", "invalid", "18446744073709551616"} {
		uassert.PanicsWithMessage(t, cur, "invalid listing cursor", func() { ListBurnedEquipmentListings(cursor, 1) })
	}

	testing.SetRealm(testing.NewUserRealm(testAdmin))
	intact := equipment.Mint(cross(cur), seller, 80, "{}")
	first := equipment.Mint(cross(cur), seller, 80, "{}")
	second := equipment.Mint(cross(cur), seller, 80, "{}")
	sold := equipment.Mint(cross(cur), seller, 80, "{}")
	testing.SetRealm(testing.NewUserRealm(seller))
	equipment.SetApprovalForAll(cross(cur), GetAddress(), true)
	ListEquipment(cross(cur), fixtureTokens[1], 1)
	ListEquipment(cross(cur), intact, 1)
	firstID := ListEquipment(cross(cur), first, 1)
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(7 * 24 * time.Hour)
	testing.SetContext(ctx)
	secondID := ListEquipment(cross(cur), second, 2)
	soldID := ListEquipment(cross(cur), sold, 1)
	testing.SetRealm(testing.NewUserRealm(buyer))
	testing.IssueCoins(GetAddress(), chain.Coins{{"ugnot", 1}})
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	Buy(cross(cur), soldID, GetListing(soldID)["assetHash"])
	testing.SetOriginSend(chain.Coins{})
	equipment.Burn(cross(cur), sold)
	testing.SetRealm(testing.NewUserRealm(testAdmin))
	equipment.Burn(cross(cur), first)
	equipment.Burn(cross(cur), second)

	page := ListBurnedEquipmentListings("", 2)
	uassert.Equal(t, 0, len(page.Rows))
	uassert.Equal(t, "3", page.NextCursor)
	page = ListBurnedEquipmentListings(page.NextCursor, 1)
	uassert.Equal(t, 1, len(page.Rows))
	uassert.Equal(t, "3", page.Rows[0]["listingId"])
	uassert.Equal(t, GetListing(firstID)["tokenId"], page.Rows[0]["tokenId"])
	uassert.Equal(t, "4", page.NextCursor)
	PurgeBurnedEquipmentListing(cross(cur), firstID)
	page = ListBurnedEquipmentListings(page.NextCursor, 1)
	uassert.Equal(t, 1, len(page.Rows))
	uassert.Equal(t, "4", page.Rows[0]["listingId"])
	uassert.Equal(t, GetListing(secondID)["tokenId"], page.Rows[0]["tokenId"])
	uassert.Equal(t, "", page.NextCursor)
	PurgeBurnedEquipmentListing(cross(cur), secondID)
	uassert.Equal(t, 0, len(ListBurnedEquipmentListings("", 100).Rows))
	uassert.Equal(t, "", ListBurnedEquipmentListings("18446744073709551615", 1).NextCursor)
}
