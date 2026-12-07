package tavernbounties

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const pkgPath = "gno.land/r/g15glzylm2vcnjlfn3y83ga75xd2kgndgr0gc4u5/tavernbounties"

func resetTestState() {
	bounties = avl.Tree{}
	nextID = 0
}

func pkgAddr() address {
	return chain.PackageAddress(pkgPath)
}

func fundRealm(amount int64) {
	testing.IssueCoins(pkgAddr(), chain.Coins{{"ugnot", amount}})
}

func balanceOf(cur realm, addr address) int64 {
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return banker_.GetCoin(addr, "ugnot")
}

func createBounty(cur realm, poster address, reward, days int64) int {
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{{"ugnot", reward}})
	return CreateBounty(cross(cur), "Fix login bug", "Fix the broken login flow", days)
}

func TestCreateBounty(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster1")

	id := createBounty(cur, poster, 5000, 7)
	uassert.Equal(t, 1, id)

	b := mustGet(id)
	uassert.Equal(t, poster, b.poster, "poster must match")
	uassert.Equal(t, int64(5000), b.reward, "reward must match")
	uassert.Equal(t, int(StatusOpen), int(b.status), "status must be open")
	uassert.Equal(t, "Fix login bug", b.title, "title must match")
	uassert.True(t, b.deadline.Equal(time.Now().Add(7*24*time.Hour)), "deadline must be now + 7 days")
	uassert.Equal(t, "- #1: Fix login bug - 5000ugnot - open\n", ListBounties(), "list must show the bounty")
}

func TestHappyPathApprove(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster2")
	builder := testutils.TestAddress("builder2")

	id := createBounty(cur, poster, 5000, 7)
	uassert.Equal(t, int64(1000000), balanceOf(cur, pkgAddr()), "realm funded")

	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)
	uassert.Equal(t, int(StatusClaimed), int(mustGet(id).status), "status must be claimed")
	uassert.Equal(t, builder, mustGet(id).builder, "builder must match")

	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitProof(cross(cur), id, "https://example.com/pr/1")
	uassert.Equal(t, int(StatusSubmitted), int(mustGet(id).status), "status must be submitted")

	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), id)
	uassert.Equal(t, int(StatusDone), int(mustGet(id).status), "status must be done")
	uassert.Equal(t, int64(5000), balanceOf(cur, builder), "builder must be paid the reward")
	uassert.Equal(t, int64(995000), balanceOf(cur, pkgAddr()), "realm must have paid out once")
}

func TestDoublePayoutFails(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster3")
	builder := testutils.TestAddress("builder3")

	id := createBounty(cur, poster, 5000, 7)
	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/pr/2")

	testing.SetRealm(testing.NewUserRealm(poster))
	Approve(cross(cur), id)
	uassert.Equal(t, int64(5000), balanceOf(cur, builder), "builder paid once")

	// Second approve must fail: the bounty is no longer submitted.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() { Approve(cross(cur), id) })
	// Timeout claim after approve must fail too.
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() { ClaimTimeout(cross(cur), id) })
	// Reject after approve must fail too.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() { Reject(cross(cur), id) })
	// Builder was paid exactly once.
	uassert.Equal(t, int64(5000), balanceOf(cur, builder), "builder must not be paid twice")
	uassert.Equal(t, int64(995000), balanceOf(cur, pkgAddr()), "realm must not pay twice")
}

func TestRejectRefundsPoster(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster4")
	builder := testutils.TestAddress("builder4")

	id := createBounty(cur, poster, 7000, 7)
	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/pr/3")

	testing.SetRealm(testing.NewUserRealm(poster))
	Reject(cross(cur), id)
	uassert.Equal(t, int(StatusCancelled), int(mustGet(id).status), "status must be cancelled")
	uassert.Equal(t, int64(7000), balanceOf(cur, poster), "poster must be refunded")
	uassert.Equal(t, int64(0), balanceOf(cur, builder), "builder must not be paid")
	uassert.Equal(t, int64(993000), balanceOf(cur, pkgAddr()), "realm must have refunded once")

	// Reject again must fail.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() { Reject(cross(cur), id) })
}

func TestCancelBeforeClaim(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster5")

	id := createBounty(cur, poster, 3000, 7)
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id)
	uassert.Equal(t, int(StatusCancelled), int(mustGet(id).status), "status must be cancelled")
	uassert.Equal(t, int64(3000), balanceOf(cur, poster), "poster must be refunded")
	uassert.Equal(t, int64(997000), balanceOf(cur, pkgAddr()), "realm must have refunded once")

	// Claim after cancel must fail.
	builder := testutils.TestAddress("builder5")
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "bounty is not open", func() { Claim(cross(cur), id) })
	// Cancel again must fail.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty cannot be cancelled in its current state", func() { Cancel(cross(cur), id) })
}

func TestCancelAfterClaimExpired(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster6")
	builder := testutils.TestAddress("builder6")

	id := createBounty(cur, poster, 4000, 7)
	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)

	// Cancel while claimed and not expired must fail.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "bounty cannot be cancelled in its current state", func() { Cancel(cross(cur), id) })

	// Force expiry, then cancel refunds the poster.
	mustGet(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(poster))
	Cancel(cross(cur), id)
	uassert.Equal(t, int(StatusCancelled), int(mustGet(id).status), "status must be cancelled")
	uassert.Equal(t, int64(4000), balanceOf(cur, poster), "poster must be refunded")
	uassert.Equal(t, int64(0), balanceOf(cur, builder), "builder must not be paid")
}

func TestClaimTimeout(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster7")
	builder := testutils.TestAddress("builder7")

	id := createBounty(cur, poster, 6000, 7)
	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)
	SubmitProof(cross(cur), id, "https://example.com/pr/4")

	// Timeout before the deadline must fail.
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "review deadline has not passed", func() { ClaimTimeout(cross(cur), id) })

	// Force expiry, then the builder claims the escrow.
	mustGet(id).deadline = time.Now().Add(-time.Hour)
	testing.SetRealm(testing.NewUserRealm(builder))
	ClaimTimeout(cross(cur), id)
	uassert.Equal(t, int(StatusDone), int(mustGet(id).status), "status must be done")
	uassert.Equal(t, int64(6000), balanceOf(cur, builder), "builder must be paid by timeout")
	uassert.Equal(t, int64(994000), balanceOf(cur, pkgAddr()), "realm must have paid out once")

	// Second timeout claim must fail.
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "bounty is not submitted", func() { ClaimTimeout(cross(cur), id) })
}

func TestWrongCallers(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster8")
	builder := testutils.TestAddress("builder8")
	other := testutils.TestAddress("other8")

	id := createBounty(cur, poster, 5000, 7)

	// Poster cannot claim own bounty.
	testing.SetRealm(testing.NewUserRealm(poster))
	uassert.AbortsWithMessage(t, cur, "poster cannot claim own bounty", func() { Claim(cross(cur), id) })

	// A third party cannot submit proof or approve.
	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(other))
	uassert.AbortsWithMessage(t, cur, "only the builder can submit proof", func() { SubmitProof(cross(cur), id, "https://example.com/x") })
	uassert.AbortsWithMessage(t, cur, "only the poster can approve", func() { Approve(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "only the poster can reject", func() { Reject(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "only the poster can cancel", func() { Cancel(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "only the builder can claim timeout", func() { ClaimTimeout(cross(cur), id) })

	// Builder cannot approve their own work.
	testing.SetRealm(testing.NewUserRealm(builder))
	SubmitProof(cross(cur), id, "https://example.com/pr/5")
	uassert.AbortsWithMessage(t, cur, "only the poster can approve", func() { Approve(cross(cur), id) })
}

func TestCreateValidation(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster9")

	// No coins sent.
	testing.SetRealm(testing.NewUserRealm(poster))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "send exactly one coin type", func() {
		CreateBounty(cross(cur), "Title", "Desc", 7)
	})

	// Zero reward.
	testing.SetOriginSend(chain.Coins{{"ugnot", 0}})
	uassert.AbortsWithMessage(t, cur, "reward must be positive", func() {
		CreateBounty(cross(cur), "Title", "Desc", 7)
	})

	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{"ugnot2", 100}})
	uassert.AbortsWithMessage(t, cur, "only ugnot accepted", func() {
		CreateBounty(cross(cur), "Title", "Desc", 7)
	})

	// Two coin types.
	testing.SetOriginSend(chain.Coins{{"ugnot", 100}, {"ugnot2", 100}})
	uassert.AbortsWithMessage(t, cur, "send exactly one coin type", func() {
		CreateBounty(cross(cur), "Title", "Desc", 7)
	})

	// Empty title.
	testing.SetOriginSend(chain.Coins{{"ugnot", 100}})
	uassert.AbortsWithMessage(t, cur, "title must not be empty", func() {
		CreateBounty(cross(cur), "", "Desc", 7)
	})

	// Bad durations.
	uassert.AbortsWithMessage(t, cur, "duration must be 1..365 days", func() {
		CreateBounty(cross(cur), "Title", "Desc", 0)
	})
	uassert.AbortsWithMessage(t, cur, "duration must be 1..365 days", func() {
		CreateBounty(cross(cur), "Title", "Desc", 366)
	})

	// Nothing was created.
	uassert.Equal(t, 0, bounties.Size(), "no bounty must be created")
	uassert.Equal(t, 0, nextID, "nextID must stay 0")
}

func TestClaimAfterExpiry(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster10")
	builder := testutils.TestAddress("builder10")

	id := createBounty(cur, poster, 5000, 7)
	mustGet(id).deadline = time.Now().Add(-time.Hour)

	// Claim after expiry must fail.
	testing.SetRealm(testing.NewUserRealm(builder))
	uassert.AbortsWithMessage(t, cur, "bounty expired", func() { Claim(cross(cur), id) })

	// Unknown bounty ID must fail.
	uassert.AbortsWithMessage(t, cur, "unknown bounty ID", func() { Claim(cross(cur), 999) })
	uassert.AbortsWithMessage(t, cur, "unknown bounty ID", func() { Approve(cross(cur), 999) })
}

func TestListGetRender(cur realm, t *testing.T) {
	defer resetTestState()
	fundRealm(1000000)
	poster := testutils.TestAddress("poster11")
	builder := testutils.TestAddress("builder11")

	uassert.Equal(t, "No bounties yet.", ListBounties(), "empty list")
	uassert.Equal(t, "404", GetBounty(1), "unknown bounty")
	uassert.Equal(t, "404", Render("abc"), "bad path")

	id1 := createBounty(cur, poster, 5000, 7)
	id2 := createBounty(cur, poster, 8000, 14)
	uassert.Equal(t, 1, id1, "first id")
	uassert.Equal(t, 2, id2, "second id")

	list := ListBounties()
	uassert.Equal(t, "- #1: Fix login bug - 5000ugnot - open\n- #2: Fix login bug - 8000ugnot - open\n", list, "list must show both bounties")

	detail := GetBounty(2)
	uassert.True(t, len(detail) > 0, "detail must not be empty")
	uassert.Equal(t, detail, Render("2"), "render by id must match GetBounty")
	uassert.Equal(t, list, Render(""), "render home must match list")
	uassert.Equal(t, "404", Render("99"), "unknown id must 404")

	testing.SetRealm(testing.NewUserRealm(builder))
	Claim(cross(cur), id1)
	uassert.Equal(t, "- #1: Fix login bug - 5000ugnot - claimed\n- #2: Fix login bug - 8000ugnot - open\n", ListBounties(), "list must show claimed status")
}
