package bastion

import (
	"testing"

	bastionpkg "gno.land/p/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	hubAdmin    = testutils.TestAddress("hub_admin")
	hubGuardian = testutils.TestAddress("hub_guardian")
	hubProposer = testutils.TestAddress("hub_proposer")
)

func TestHubEndToEnd(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(hubAdmin))
	Bootstrap(cross(cur), "Bastion Test Hub")

	uassert.True(t, HasRole(bastionpkg.RoleAdmin, hubAdmin))
	uassert.False(t, IsPaused())

	GrantRole(cross(cur), bastionpkg.RoleGuardian, hubGuardian, 0)
	GrantRole(cross(cur), bastionpkg.RoleProposer, hubProposer, 0)
	SetTimelockConfig(cross(cur), 5, 3600, 2)

	// Register a protected realm
	RegisterRealm(cross(cur), "gno.land/r/g16xt45hz2m7dwzx2w6dz90q7asn9c7lf00eq82l/bastion_vault", "Bastion Vault", "Protected treasury")
	uassert.Equal(t, 1, RegistryCount())

	// Proposer queues operation
	testing.SetRealm(testing.NewUserRealm(hubProposer))
	opID := Propose(cross(cur), "bastion_vault", "set_cap", "5000000ugnot", 5)
	uassert.Equal(t, 1, OperationCount())

	// Admin approves -> reaches threshold 2/2
	testing.SetRealm(testing.NewUserRealm(hubAdmin))
	Approve(cross(cur), opID)

	// Advance heights past 5s timelock
	testing.SkipHeights(3)

	// Admin executes
	res := Execute(cross(cur), opID)
	uassert.Equal(t, "bastion_vault:set_cap", res)

	// Guardian pauses globally
	testing.SetRealm(testing.NewUserRealm(hubGuardian))
	Pause(cross(cur), "incident drill")
	uassert.True(t, IsPaused())

	// Admin unpauses
	testing.SetRealm(testing.NewUserRealm(hubAdmin))
	Unpause(cross(cur))
	uassert.False(t, IsPaused())

	// Render & JSON snapshot work cleanly
	uassert.NotEmpty(t, Render(""))
	uassert.NotEmpty(t, Render("roles"))
	uassert.NotEmpty(t, Render("timelock"))
	uassert.NotEmpty(t, Render("registry"))
	uassert.NotEmpty(t, GetStateJSON())
}
