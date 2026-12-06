package hearthvault

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
	dave  = testutils.TestAddress("dave") // never an owner
)

func resetState() {
	vaults = nil
	proposals = nil
}

func ugnot(amt int64) chain.Coins {
	return chain.Coins{{Denom: "ugnot", Amount: amt}}
}

// depositAs simulates a user deposit: the envelope is set with
// SetOriginSend and the coins are issued to the realm address, mirroring
// how a real maketx call -send lands funds at the realm.
func depositAs(cur realm, who address, vaultID uint64, amt int64) {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(ugnot(amt))
	testing.IssueCoins(chain.PackageAddress("gno.land/r/g1r3vl49fgey4m0tmy3z07lmk5f4vel2pxcllg9t/hearthvault"), ugnot(amt))
	Deposit(cross(cur), vaultID)
	testing.SetOriginSend(nil)
}

func balanceOf(cur realm, a address) int64 {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoin(a, "ugnot")
}

func TestCreateVaultValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "name must be 1-64 characters",
		func() { CreateVault(cross(cur), "  ", "", 1) })
	uassert.AbortsWithMessage(t, cur, "threshold must be between 1 and the number of owners",
		func() { CreateVault(cross(cur), "Treasury", "", 0) })
	uassert.AbortsWithMessage(t, cur, "threshold must be between 1 and the number of owners",
		func() { CreateVault(cross(cur), "Treasury", "", 2) }) // only alice so far
	uassert.AbortsWithMessage(t, cur, "invalid owner address: not-an-address",
		func() { CreateVault(cross(cur), "Treasury", "not-an-address", 1) })

	id := CreateVault(cross(cur), "Treasury", bob.String()+","+carol.String(), 2)
	uassert.Equal(t, uint64(1), id)
	v := getVault(id)
	uassert.Equal(t, 3, len(v.Owners)) // alice auto-added + bob + carol
	uassert.True(t, isOwner(v, alice))
	uassert.Equal(t, int64(0), v.Balance)
	uassert.Equal(t, int64(1), VaultCount())
}

func TestCreateVaultDuplicateOwnersDeduped(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Dup", bob.String()+", "+bob.String()+","+alice.String(), 2)
	uassert.Equal(t, 2, len(getVault(id).Owners))
}

func TestDeposit(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Treasury", bob.String(), 2)

	// Deposit with nothing sent aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "no ugnot sent with this call",
		func() { Deposit(cross(cur), id) })

	// Foreign denom aborts.
	testing.SetOriginSend(chain.Coins{{Denom: "atom", Amount: 5}})
	uassert.AbortsWithMessage(t, cur, "only ugnot deposits are accepted",
		func() { Deposit(cross(cur), id) })
	testing.SetOriginSend(nil)

	// Anyone can deposit, including non-owners; deposits accumulate.
	depositAs(cur, dave, id, 700)
	depositAs(cur, bob, id, 300)
	uassert.Equal(t, int64(1000), VaultBalance(id))
}

func TestProposeValidation(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Treasury", bob.String(), 2)
	depositAs(cur, alice, id, 1000)

	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, "only vault owners can propose",
		func() { Propose(cross(cur), id, dave, 100, "x") })

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "amount must be positive",
		func() { Propose(cross(cur), id, dave, 0, "x") })
	uassert.AbortsWithMessage(t, cur, "amount exceeds vault balance",
		func() { Propose(cross(cur), id, dave, 1001, "x") })
	uassert.AbortsWithMessage(t, cur, "recipient address is empty",
		func() { Propose(cross(cur), id, address(""), 100, "x") })
	uassert.Equal(t, int64(0), ProposalCount())
}

func TestThresholdOneExecutesImmediately(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Solo", "", 1)
	depositAs(cur, alice, id, 500)

	before := balanceOf(cur, dave)
	testing.SetRealm(testing.NewUserRealm(alice))
	pid := Propose(cross(cur), id, dave, 200, "pay dave")
	uassert.Equal(t, "executed", ProposalStatus(pid))
	uassert.Equal(t, int64(300), VaultBalance(id))
	uassert.Equal(t, before+200, balanceOf(cur, dave))
}

func TestTwoOfTwoFlow(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Duo", bob.String(), 2)
	depositAs(cur, alice, id, 1000)

	testing.SetRealm(testing.NewUserRealm(alice))
	pid := Propose(cross(cur), id, carol, 400, "grant")
	uassert.Equal(t, "open", ProposalStatus(pid)) // proposer's approval alone is 1/2

	// Proposer cannot approve twice.
	uassert.AbortsWithMessage(t, cur, "caller has already approved this proposal",
		func() { Approve(cross(cur), pid) })

	// Non-owner cannot approve.
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsWithMessage(t, cur, "only vault owners can approve",
		func() { Approve(cross(cur), pid) })

	// Second owner reaches the threshold: executes in the same call.
	before := balanceOf(cur, carol)
	testing.SetRealm(testing.NewUserRealm(bob))
	Approve(cross(cur), pid)
	uassert.Equal(t, "executed", ProposalStatus(pid))
	uassert.Equal(t, int64(600), VaultBalance(id))
	uassert.Equal(t, before+400, balanceOf(cur, carol))

	// Executed proposals reject further approvals.
	uassert.AbortsWithMessage(t, cur, "proposal already executed",
		func() { Approve(cross(cur), pid) })
}

func TestCancelProposal(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Duo", bob.String(), 2)
	depositAs(cur, alice, id, 1000)

	testing.SetRealm(testing.NewUserRealm(alice))
	pid := Propose(cross(cur), id, carol, 100, "temp")

	// Only the proposer can cancel.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the proposer can cancel this proposal",
		func() { CancelProposal(cross(cur), pid) })

	testing.SetRealm(testing.NewUserRealm(alice))
	CancelProposal(cross(cur), pid)
	uassert.Equal(t, "cancelled", ProposalStatus(pid))
	uassert.Equal(t, int64(1000), VaultBalance(id)) // nothing moved

	// Cancelled proposals reject approvals.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "proposal already cancelled",
		func() { Approve(cross(cur), pid) })
}

func TestExecutionRechecksBalance(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Duo", bob.String(), 2)
	depositAs(cur, alice, id, 1000)

	testing.SetRealm(testing.NewUserRealm(alice))
	p1 := Propose(cross(cur), id, carol, 800, "first")
	p2 := Propose(cross(cur), id, carol, 800, "second")

	// First proposal executes, leaving 200.
	testing.SetRealm(testing.NewUserRealm(bob))
	Approve(cross(cur), p1)
	uassert.Equal(t, int64(200), VaultBalance(id))

	// Second proposal's final approval now aborts: funds are gone.
	uassert.AbortsWithMessage(t, cur, "vault balance no longer covers this proposal; deposit more funds and retry the approval",
		func() { Approve(cross(cur), p2) })
	uassert.Equal(t, "open", ProposalStatus(p2))

	// After a fresh deposit the same approval goes through.
	depositAs(cur, alice, id, 600)
	testing.SetRealm(testing.NewUserRealm(bob))
	Approve(cross(cur), p2)
	uassert.Equal(t, "executed", ProposalStatus(p2))
	uassert.Equal(t, int64(0), VaultBalance(id))
}

func TestRender(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateVault(cross(cur), "Dragon Hoard", bob.String(), 2)
	depositAs(cur, alice, id, 1_500_000)

	home := Render("")
	uassert.True(t, strings.Contains(home, "Dragon Hoard"))
	uassert.True(t, strings.Contains(home, "1.5 GNOT"))

	page := Render("vault/1")
	uassert.True(t, strings.Contains(page, "Dragon Hoard"))
	uassert.True(t, strings.Contains(page, alice.String()))
	uassert.True(t, strings.Contains(Render("vault/99"), "not found"))
}

func TestFormatGNOT(cur realm, t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatGNOT(0))
	uassert.Equal(t, "1 GNOT", FormatGNOT(1_000_000))
	uassert.Equal(t, "1.5 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "0.000001 GNOT", FormatGNOT(1))
	uassert.Equal(t, "12.34 GNOT", FormatGNOT(12_340_000))
}
