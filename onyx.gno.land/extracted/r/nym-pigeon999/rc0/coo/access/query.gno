package access

import "gno.land/p/nym-pigeon999/rc0/access/v0"

// Admin is the admin account.
func Admin() address {
	return manager.Admin()
}

// PendingAdmin is the proposed next admin ("" when none).
func PendingAdmin() address {
	return manager.PendingAdmin()
}

// IsAdmin reports whether account is the admin.
// Gate actions that move funds or authority on it, not on IsAuthority.
func IsAdmin(account address) bool {
	return manager.IsAdmin(account)
}

// IsAuthority reports whether account is the admin or holds RoleGovernance.
func IsAuthority(account address) bool {
	return manager.IsAdmin(account) || manager.HasRole(RoleGovernance, account)
}

// HasRole reports whether account holds the role (false for unknown roles and the empty address).
func HasRole(roleID uint64, account address) bool {
	return manager.HasRole(roleID, account)
}

// RoleGrantor is the role whose members may grant and revoke roleID besides the admin
// (0: the admin only, and for unknown roles).
func RoleGrantor(roleID uint64) uint64 {
	role := manager.Role(roleID)
	if role == nil {
		return access.NoGrantor
	}

	return role.Grantor()
}

// RoleLabel is the label of a role ("" for unknown roles).
func RoleLabel(roleID uint64) string {
	role := manager.Role(roleID)
	if role == nil {
		return ""
	}

	return role.Label()
}

// RoleSize is the number of members of a role (0 for unknown roles).
func RoleSize(roleID uint64) int {
	role := manager.Role(roleID)
	if role == nil {
		return 0
	}

	return role.Size()
}
