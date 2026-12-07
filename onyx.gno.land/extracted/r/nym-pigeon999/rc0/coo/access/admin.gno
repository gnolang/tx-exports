package access

// ProposeAdmin proposes candidate as the next admin;
// the seat moves when candidate calls AcceptAdmin.
// A new proposal replaces the previous one, and "" withdraws it.
// Admin only.
func ProposeAdmin(cur realm, candidate address) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	must(manager.ProposeAdmin(caller, candidate))
	emitAdminProposed(manager.Admin(), candidate, caller)
}

// AcceptAdmin takes the admin seat.
// Only the proposed admin (PendingAdmin).
func AcceptAdmin(cur realm) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	previous := manager.Admin()
	must(manager.AcceptAdmin(caller))
	emitAdminTransferred(previous, caller)
}

// AddRole creates a role that only the admin grants and returns its id.
// Admin only.
func AddRole(cur realm, label string) uint64 {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	roleID, err := manager.AddRole(caller, label)
	must(err)
	emitRoleLabeled(EventRoleAdded, roleID, label, caller)

	return roleID
}

// SetRoleLabel renames a role. Admin only.
func SetRoleLabel(cur realm, roleID uint64, label string) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	must(manager.SetRoleLabel(caller, roleID, label))
	emitRoleLabeled(EventRoleLabelSet, roleID, label, caller)
}

// GrantRole adds account to a role.
// The admin, or a member of the role's grantor (RoleGovernance for RoleKeeper).
func GrantRole(cur realm, roleID uint64, account address) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	must(manager.Grant(caller, roleID, account))
	emitRoleChanged(EventRoleGranted, roleID, account, caller)
}

// RevokeRole removes account from a role.
// The admin, or a member of the role's grantor (RoleGovernance for RoleKeeper).
func RevokeRole(cur realm, roleID uint64, account address) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	must(manager.Revoke(caller, roleID, account))
	emitRoleChanged(EventRoleRevoked, roleID, account, caller)
}

// RenounceRole lets the caller drop one of its own roles
// (e.g. a key it believes leaked, governance included).
// callerConfirmation must be the caller's address.
func RenounceRole(cur realm, roleID uint64, callerConfirmation address) {
	assertNoCoins(cur)

	caller := cur.Previous().Address()
	must(manager.Renounce(caller, roleID, callerConfirmation))
	emitRoleChanged(EventRoleRevoked, roleID, caller, caller)
}
