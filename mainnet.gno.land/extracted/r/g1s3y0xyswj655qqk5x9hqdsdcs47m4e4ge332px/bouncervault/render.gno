package bouncervault

import "strconv"

// Render returns a safe static summary for gnoweb.
func Render(path string) string {
	return "# Protected Vault\n\n" +
		"This vault is the reference integration for BOUNCER. Every transfer is checked against the owner's on-chain policies before coins move.\n\n" +
		"- Pending transfers: " + strconv.Itoa(len(pending)) + "\n" +
		"- Executed transfers: " + strconv.Itoa(int(statExecuted)) + "\n" +
		"- Blocked attempts: " + strconv.Itoa(int(statBlocked)) + "\n" +
		"- Vault coin balance: " + strconv.Itoa(int(vaultCoinBalance())) + " ugnot\n\n" +
		"Deposits must use the Deposit function so the ledger can credit the correct owner."
}
