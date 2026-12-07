package treasury

import (
	"strconv"

	"gno.land/r/nym-pigeon999/rc2/coo/access"
)

// Render shows the treasury's address, who may withdraw and its balance.
func Render(_ string) string {
	return "# Coo treasury\n\n" +
		"Collects Coo service fees. Withdrawals need the treasury manager role.\n\n" +
		"- address: `" + Address().String() + "`\n" +
		"- withdrawals: role " + strconv.FormatUint(access.RoleTreasuryManager, 10) + " " +
		access.RoleLabel(access.RoleTreasuryManager) + " of the access realm `" + access.Address().String() + "`\n" +
		"- balance: " + strconv.FormatInt(Balance(), 10) + " " + Denom + "\n"
}
