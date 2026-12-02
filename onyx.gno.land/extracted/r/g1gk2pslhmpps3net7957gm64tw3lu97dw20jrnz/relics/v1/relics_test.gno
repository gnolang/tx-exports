package relics

import (
	"chain"
	"chain/banker"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/house/v1"
)

var (
	seller = testutils.TestAddress("seller")
	alice  = testutils.TestAddress("alice")
	bob    = testutils.TestAddress("bob")
	carol  = testutils.TestAddress("carol")
)

const gnot = 1_000_000

func balance(who address) int64 {
	return banker.NewReadonlyBanker().GetCoin(who, "ugnot")
}

func commit(cur realm, who address, id string, bid, deposit int64, salt string) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", deposit)})
	// the test VM does not move -send coins, so credit the escrow by hand
	testing.IssueCoins(house.Address(), chain.Coins{chain.NewCoin("ugnot", deposit)})
	house.Commit(cross(cur), id, house.HashFor(id, bid, salt, who))
	testing.SetOriginSend(nil)
}

// Full story: mint, list, 3 sealed bids (one never revealed), Vickrey
// settlement, NFT handover, refunds and penalty.
func TestVickreyAuctionEndToEnd(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(seller))
	tid := Mint(cross(cur))
	uassert.Equal(t, seller, OwnerOf(tid))
	Approve(cross(cur), house.Address(), tid)
	id := house.CreateAuction(cross(cur), CollectionKey, tid, 10*gnot, 10, 10, true, false)
	uassert.Equal(t, house.Address(), OwnerOf(tid), "NFT should be in escrow")

	commit(cur, alice, id, 60*gnot, 100*gnot, "a-salt")
	commit(cur, bob, id, 45*gnot, 50*gnot, "b-salt")
	commit(cur, carol, id, 90*gnot, 200*gnot, "c-salt") // carol will not reveal

	board := house.Render("lot/" + id)
	uassert.True(t, strings.Contains(board, "🔒 sealed"), board)

	testing.SkipHeights(121) // > 10 min: reveal phase
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "do not match", func() { house.Reveal(cross(cur), id, 61*gnot, "a-salt") })
	house.Reveal(cross(cur), id, 60*gnot, "a-salt")
	testing.SetRealm(testing.NewUserRealm(bob))
	house.Reveal(cross(cur), id, 45*gnot, "b-salt")

	testing.SkipHeights(121) // reveal over
	testing.SetRealm(testing.NewUserRealm(carol))
	house.Settle(cross(cur), id)

	uassert.Equal(t, alice, OwnerOf(tid), "winner gets the NFT")
	// Vickrey: pays bob's 45, plus carol's 10% penalty of 200 = 20
	uassert.Equal(t, int64(65*gnot), balance(seller))

	testing.SetRealm(testing.NewUserRealm(alice))
	house.Claim(cross(cur), id)
	uassert.Equal(t, int64(55*gnot), balance(alice)) // 100 - 45
	testing.SetRealm(testing.NewUserRealm(bob))
	house.Claim(cross(cur), id)
	uassert.Equal(t, int64(50*gnot), balance(bob))
	testing.SetRealm(testing.NewUserRealm(carol))
	house.Claim(cross(cur), id)
	uassert.Equal(t, int64(180*gnot), balance(carol))
	uassert.AbortsContains(t, cur, "already claimed", func() { house.Claim(cross(cur), id) })

	uassert.Equal(t, int64(0), balance(house.Address()), "escrow fully paid out")
	uassert.True(t, strings.Contains(house.Render("lot/"+id), "SOLD"))
}

func TestCannotListWithoutApproval(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	tid := Mint(cross(cur))
	uassert.AbortsContains(t, cur, "cannot escrow NFT", func() {
		house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false, false)
	})
}

func TestCannotListSomeoneElsesRelic(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	tid := Mint(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "does not own", func() {
		house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false, false)
	})
}

func TestCancelReturnsNFT(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	tid := Mint(cross(cur))
	Approve(cross(cur), house.Address(), tid)
	id := house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false, false)
	house.Cancel(cross(cur), id)
	uassert.Equal(t, carol, OwnerOf(tid))
}

func TestMintLimit(cur realm, t *testing.T) {
	who := testutils.TestAddress("collector")
	testing.SetRealm(testing.NewUserRealm(who))
	Mint(cross(cur))
	Mint(cross(cur))
	Mint(cross(cur))
	uassert.AbortsContains(t, cur, "already found 3", func() { Mint(cross(cur)) })
	uassert.True(t, strings.Contains(Render(""), "Tavern Relics"))
	uassert.True(t, strings.Contains(house.Render(""), "Lot"))
}

func TestStandardDepositsAndAPI(cur realm, t *testing.T) {
	seller2 := testutils.TestAddress("seller2")
	testing.SetRealm(testing.NewUserRealm(seller2))
	tid := Mint(cross(cur))
	Approve(cross(cur), house.Address(), tid)
	id := house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, true, true)

	// owner index follows the NFT into escrow
	uassert.Equal(t, 0, len(TokensOf(seller2)))
	uassert.True(t, strings.Contains(Render("api/relic/"+tid), `"atAuction":true`))

	bidder := testutils.TestAddress("tiered")
	testing.SetRealm(testing.NewUserRealm(bidder))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 3*gnot)})
	uassert.AbortsContains(t, cur, "standard deposits", func() {
		house.Commit(cross(cur), id, house.HashFor(id, 3*gnot, "s", bidder))
	})
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 5*gnot)})
	testing.IssueCoins(house.Address(), chain.Coins{chain.NewCoin("ugnot", 5*gnot)})
	house.Commit(cross(cur), id, house.HashFor(id, 3*gnot, "s", bidder))
	testing.SetOriginSend(nil)

	lots := house.Render("api/lots")
	uassert.True(t, strings.Contains(lots, `"standard":true`), lots)
	uassert.True(t, strings.Contains(lots, `"phase":"commit"`), lots)
	one := house.Render("api/lot/" + id)
	uassert.True(t, strings.Contains(one, `"deposit":5000000`), one)
	uassert.False(t, strings.Contains(one, `"amount"`), "sealed bids must not leak")
	uassert.True(t, strings.Contains(house.Render("lot/"+id), "standard deposits"))
}

func TestArtAndOwnerIndex(cur realm, t *testing.T) {
	who := testutils.TestAddress("artlover")
	testing.SetRealm(testing.NewUserRealm(who))
	a := Mint(cross(cur))
	b := Mint(cross(cur))
	uassert.Equal(t, 2, len(TokensOf(who)))
	TransferFrom(cross(cur), who, alice, a)
	got := TokensOf(who)
	uassert.Equal(t, 1, len(got))
	uassert.Equal(t, b, got[0])

	svg := Render("svg/" + b)
	uassert.True(t, strings.HasPrefix(svg, "<svg"), svg)
	uassert.True(t, strings.Contains(svg, plainName(b)))
	uassert.True(t, strings.HasPrefix(ArtDataURI(b), "data:image/svg+xml;base64,"))
	uassert.Equal(t, "", Render("svg/99999"))
	owner := Render("api/owner/" + who.String())
	uassert.True(t, strings.Contains(owner, `"mintsLeft":1`), owner)
	uassert.True(t, strings.Contains(Render(""), "<gno-columns>"))
	uassert.True(t, strings.Contains(Render("relic/"+b), "data:image/svg+xml"))
}

func TestRarityDistribution(t *testing.T) {
	counts := map[string]int{}
	for i := 1; i <= 999; i++ {
		counts[rarityName(strconv.Itoa(i))]++
	}
	uassert.True(t, counts[rarityLegendary] > 10 && counts[rarityLegendary] < 80)
	uassert.True(t, counts[rarityRare] > 100 && counts[rarityRare] < 280)
}
