package relics

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/g1gk2pslhmpps3net7957gm64tw3lu97dw20jrnz/house"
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
	id := house.CreateAuction(cross(cur), CollectionKey, tid, 10*gnot, 10, 10, true)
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
		house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false)
	})
}

func TestCannotListSomeoneElsesRelic(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	tid := Mint(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "does not own", func() {
		house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false)
	})
}

func TestCancelReturnsNFT(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(carol))
	tid := Mint(cross(cur))
	Approve(cross(cur), house.Address(), tid)
	id := house.CreateAuction(cross(cur), CollectionKey, tid, gnot, 10, 10, false)
	house.Cancel(cross(cur), id)
	uassert.Equal(t, carol, OwnerOf(tid))
}

func TestMintLimit(cur realm, t *testing.T) {
	who := testutils.TestAddress("collector")
	testing.SetRealm(testing.NewUserRealm(who))
	Mint(cross(cur))
	Mint(cross(cur))
	Mint(cross(cur))
	uassert.AbortsContains(t, cur, "already carry 3", func() { Mint(cross(cur)) })
	uassert.True(t, strings.Contains(Render(""), "Tavern Relics"))
	uassert.True(t, strings.Contains(house.Render(""), "Lot"))
}
