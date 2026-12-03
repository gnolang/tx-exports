package bastion_vault

import (
	"chain"
	"testing"

	"gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	vAdmin    = testutils.TestAddress("vault_admin")
	vGuardian = testutils.TestAddress("vault_guardian")
	vUser     = testutils.TestAddress("vault_user")
)

func TestVaultComposableSecurity(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(vAdmin))
	Bootstrap(cross(cur))

	GrantRole(cross(cur), bastion.RoleGuardian, vGuardian, 0)
	SetTimelockConfig(cross(cur), 5, 3600, 1)

	// Simulate an incoming 2,000,000 ugnot deposit into the vault
	testing.IssueCoins(vaultAddr, chain.Coins{{Denom: DefaultDenom, Amount: 2_000_000}})
	testing.SetRealm(testing.NewUserRealm(vUser))
	testing.SetOriginSend(chain.Coins{{Denom: DefaultDenom, Amount: 2_000_000}})
	got := Deposit(cross(cur))
	uassert.Equal(t, int64(2_000_000), got)
	uassert.Equal(t, int64(2_000_000), Balance())

	// Admin fast-withdraws 600,000 ugnot (within 1,000,000/hr rate limit)
	testing.SetOriginSend(chain.Coins{})
	testing.SetRealm(testing.NewUserRealm(vAdmin))
	WithdrawFast(cross(cur), vUser, 600_000)
	uassert.Equal(t, int64(1_400_000), Balance())

	// Queue a timelocked large withdrawal of 500,000 ugnot
	opID := ProposeLargeWithdraw(cross(cur), vUser, 500_000, 5)
	testing.SkipHeights(3)
	ExecuteWithdraw(cross(cur), opID)
	uassert.Equal(t, int64(900_000), Balance())

	// Guardian triggers emergency pause
	testing.SetRealm(testing.NewUserRealm(vGuardian))
	EmergencyPause(cross(cur), "suspicious outflow")
	uassert.True(t, guard.IsPaused())

	// Render works cleanly
	uassert.NotEmpty(t, Render(""))
}
