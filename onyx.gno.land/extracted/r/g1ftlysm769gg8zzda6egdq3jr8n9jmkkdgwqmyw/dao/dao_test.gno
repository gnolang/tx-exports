package dao

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// Must equal the module path in gnomod.toml. The deploy script rewrites both.
const testPkgPath = "gno.land/r/g1ftlysm769gg8zzda6egdq3jr8n9jmkkdgwqmyw/dao"

// Addresses taken from the official Gno docs and examples.
var (
	alice    = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob      = address("g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec")
	carol    = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	stranger = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

func reset() {
	members = nil
	proposals = nil
	treasury = 0
	totalWt = 0
}

func balance(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestFundBuildsWeight(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errPayment, func() { Fund(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 600}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 50}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	Fund(cross(cur))

	uassert.Equal(t, int64(1050), TreasuryBalance())
	uassert.Equal(t, 3, MemberCount())
	uassert.True(t, strings.Contains(MemberJSON(alice.String()), `"funded":650`), "alice weight adds up")
	uassert.True(t, strings.Contains(MemberJSON(stranger.String()), `"member":false`), "stranger is not a member")
	uassert.True(t, strings.Contains(StatsJSON(), `"totalWeight":1050`), "stats")
}

func TestProposeRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 600}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 50}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	Fund(cross(cur))

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotMember, func() { Propose(cross(cur), "x", "", 10, 3600) })
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errTitle, func() { Propose(cross(cur), " ", "", 10, 3600) })
	uassert.AbortsWithMessage(t, cur, errDescription, func() { Propose(cross(cur), "x", strings.Repeat("y", 501), 10, 3600) })
	uassert.AbortsWithMessage(t, cur, errAmount, func() { Propose(cross(cur), "x", "", 0, 3600) })
	uassert.AbortsWithMessage(t, cur, errAmount, func() { Propose(cross(cur), "x", "", 2000, 3600) })
	uassert.AbortsWithMessage(t, cur, errDuration, func() { Propose(cross(cur), "x", "", 10, 5) })
	uassert.Equal(t, 0, ProposalCount())
}

func TestApprovedProposalIsPaid(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 600}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 50}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	Fund(cross(cur))

	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	id := Propose(cross(cur), "Fund a [x](http://evil) meetup", "Pizza.", 400, 3600)
	uassert.Equal(t, 1, id)
	uassert.False(t, strings.Contains(Render("1"), "[x]("), "markdown links are escaped")
	uassert.True(t, strings.Contains(Render(""), "Treasury"), "list shows the treasury")

	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errNotMember, func() { Vote(cross(cur), id, true) })
	uassert.AbortsWithMessage(t, cur, errStillVoting, func() { Execute(cross(cur), id) })

	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, true)
	uassert.AbortsWithMessage(t, cur, errAlreadyVote, func() { Vote(cross(cur), id, false) })
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), id, false)
	uassert.True(t, strings.Contains(ProposalJSON(id), `"yes":650`), "yes weight")
	uassert.True(t, strings.Contains(ProposalJSON(id), `"no":300`), "no weight")

	testing.SkipHeights(750) // 750 blocks x 5s = 3750s, past the 3600s voting period
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, errVotingOver, func() { Vote(cross(cur), id, true) })

	before := balance(carol)
	testing.SetRealm(testing.NewUserRealm(stranger)) // anyone may execute
	testing.SetOriginSend(chain.Coins{})
	Execute(cross(cur), id)
	uassert.Equal(t, int64(400), balance(carol)-before)
	uassert.Equal(t, int64(650), TreasuryBalance())
	uassert.True(t, strings.Contains(ProposalJSON(id), `"status":"paid"`), "paid")
	uassert.AbortsWithMessage(t, cur, errExecuted, func() { Execute(cross(cur), id) })
}

func TestNoQuorumOrNoMajorityIsRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 600}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 600}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 300}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 300}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 100}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 100}})
	Fund(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.IssueCoins(chain.PackageAddress(testPkgPath), chain.Coins{{Denom: "ugnot", Amount: 50}})
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 50}})
	Fund(cross(cur))

	// Only carol votes: 100 of 1050 is below half of the weight.
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{})
	small := Propose(cross(cur), "Small", "", 100, 120)
	Vote(cross(cur), small, true)
	// Alice and bob take part, but the larger side votes no.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	against := Propose(cross(cur), "Against", "", 100, 120)
	Vote(cross(cur), against, false)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{})
	Vote(cross(cur), against, true)

	testing.SkipHeights(30) // 150s, past the 120s voting period
	before := balance(carol)
	testing.SetRealm(testing.NewUserRealm(stranger))
	testing.SetOriginSend(chain.Coins{})
	Execute(cross(cur), small)
	Execute(cross(cur), against)

	uassert.True(t, strings.Contains(ProposalJSON(small), `"status":"rejected"`), "no quorum")
	uassert.True(t, strings.Contains(ProposalJSON(against), `"status":"rejected"`), "majority no")
	uassert.Equal(t, int64(0), balance(carol)-before)
	uassert.Equal(t, int64(1050), TreasuryBalance())
}

func TestUnknownProposal(cur realm, t *testing.T) {
	reset()
	uassert.AbortsWithMessage(t, cur, errUnknown, func() { Execute(cross(cur), 9) })
	uassert.True(t, strings.Contains(Render("9"), "not found"), "unknown id renders a message")
	uassert.True(t, strings.Contains(Render(""), "No proposals yet"), "empty list")
}
