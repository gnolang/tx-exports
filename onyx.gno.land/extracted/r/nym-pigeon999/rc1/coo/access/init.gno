// Package access is the permission registry shared by the Coo realms,
// in the style of gnoswap's access realm.
// One place holds the admin and the role members,
// and the Coo realm and the treasury only read it (IsAdmin, IsAuthority, HasRole).
//
//   - admin: the root of trust, the deployer at first,
//     held in an ownable.Ownable (gno.land/p/nt/ownable/v0).
//     It moves its seat in two steps (ProposeAdmin, then AcceptAdmin by the successor,
//     so a mistyped address never takes it) and grants or revokes every role.
//   - RoleGovernance: operators the admin appoints (accounts or a governance realm).
//     They share the Coo settings with the admin (IsAuthority) and grant and revoke the keeper role.
//     They cannot move the admin seat, add governance members, grant the treasury manager role,
//     or move funds in the Coo realm (Sweep and SetFeeCollector are admin only),
//     so a leaked governance key cannot take over or take money: the admin revokes it.
//   - RoleKeeper: claim relayers of the Coo realm.
//     Granted by the admin or governance.
//   - RoleTreasuryManager: may withdraw from the treasury.
//     Granted by the admin only.
//
// All roles start empty.
// Grant them to keys other than the admin's,
// so a leaked keeper, manager or governance key cannot grant itself more.
// This does not protect against a leaked admin key:
// it can grant any role, including RoleTreasuryManager, and withdraw.
// Keep the admin on a multisig or a governance realm.
// More roles (granted by the admin only) can be added with AddRole.
//
// Every exported function resolves its caller once, from cur, and passes that address down.
// Failures panic as "access: <code>: <detail>".
package access

import "gno.land/p/nym-pigeon999/rc1/access/v0"

func init(cur realm) {
	self = cur.Address()
	initialize(adminOf(cur.Previous().Address(), self))
}

// adminOf is the admin of a fresh deployment: the package creator.
// A real MsgAddPackage always has one.
// Only the gno test runner loads a package without a creator;
// the seat then goes to this realm's own address, which no key controls (tests act as this realm).
func adminOf(creator, realmAddress address) address {
	if creator == "" {
		return realmAddress
	}

	return creator
}

// initialize sets up a manager administered by admin, with the built-in roles and no members.
// Governance grants the keeper role; the admin alone grants the others.
func initialize(admin address) {
	manager = access.New(admin)

	keeperRole, err := manager.AddRole(admin, "keeper")
	must(err)
	invariant(keeperRole == RoleKeeper, "unexpected keeper role id")

	managerRole, err := manager.AddRole(admin, "treasury_manager")
	must(err)
	invariant(managerRole == RoleTreasuryManager, "unexpected treasury manager role id")

	governanceRole, err := manager.AddRole(admin, "governance")
	must(err)
	invariant(governanceRole == RoleGovernance, "unexpected governance role id")

	must(manager.SetRoleGrantor(admin, RoleKeeper, RoleGovernance))
}
