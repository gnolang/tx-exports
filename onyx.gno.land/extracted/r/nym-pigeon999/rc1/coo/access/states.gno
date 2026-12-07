package access

import "gno.land/p/nym-pigeon999/rc1/access/v0"

// Roles created at deployment.
const (
	// RoleKeeper members relay claims and may gatekeep shared campaigns.
	// Granted by the admin or RoleGovernance.
	RoleKeeper uint64 = 1
	// RoleTreasuryManager members may withdraw from the Coo treasury.
	// Granted by the admin only.
	RoleTreasuryManager uint64 = 2
	// RoleGovernance members share the Coo settings with the admin and grant RoleKeeper.
	// Granted by the admin only.
	RoleGovernance uint64 = 3
)

var (
	// manager holds the admin and the roles.
	manager *access.Manager
	// self is this realm's address, read from its own frame at init.
	self address
)
