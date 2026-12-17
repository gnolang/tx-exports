// Package hearth_status2 is the public dashboard. It reads the vault and the
// guard and shows, to anyone with no wallet, what Hearth is doing and whether
// its own books add up.
package hearth_status2

import (
	"strconv"

	hguard "gno.land/r/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearth_guard"
	vault "gno.land/r/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearth_vault2"
)

func Render(path string) string {
	staked, accounts, harvests := vault.Stats()
	lockup, halted := hguard.Snapshot()
	ok, report := vault.Audit()

	out := "# Hearth status\n\nTestnet only. No real value.\n\n"
	out += "## Vault\n\n"
	out += "- Accounts: " + strconv.Itoa(accounts) + "\n"
	out += "- Total staked (6 decimals): " + strconv.FormatInt(staked, 10) + "\n"
	out += "- Harvests run: " + strconv.FormatInt(harvests, 10) + "\n\n"
	out += "## GnoSwap settings Hearth watches\n\n"
	out += "- Undelegation lockup: " + strconv.FormatInt(lockup, 10) + " seconds\n"
	if halted {
		out += "- Withdrawals: HALTED\n\n"
	} else {
		out += "- Withdrawals: open\n\n"
	}
	out += "## On-chain check\n\n"
	if ok {
		out += "**All checks pass.**\n\n"
	} else {
		out += "**A check failed.**\n\n"
	}
	out += report
	return out
}
