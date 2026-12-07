package access

import (
	"strconv"

	"gno.land/p/nym-pigeon999/rc0/access/v0"
)

// Render shows the admin and every role: its label, who grants it and its member count.
func Render(_ string) string {
	out := "# Coo access\n\n" +
		"Permissions of the Coo realm and the treasury.\n\n" +
		"- admin: `" + Admin().String() + "`\n" +
		"- pending admin: `" + PendingAdmin().String() + "`\n"

	// Role ids are assigned from 1 and never removed.
	for roleID := uint64(1); manager.Role(roleID) != nil; roleID++ {
		grantedBy := "admin"
		if grantor := RoleGrantor(roleID); grantor != access.NoGrantor {
			grantedBy += " or " + RoleLabel(grantor)
		}

		out += "- role " + formatRoleID(roleID) + " " + RoleLabel(roleID) + " (granted by " + grantedBy + "): " +
			strconv.Itoa(RoleSize(roleID)) + " members\n"
	}

	return out
}
