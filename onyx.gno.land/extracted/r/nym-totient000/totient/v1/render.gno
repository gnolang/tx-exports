package totient

import "strconv"

// Render is the realm's public page.
func Render(path string) string {
	return "# Totient\n\n" +
		"Google sign-in, verified on chain. This realm checks the RS256 signature with `crypto/modexp`, " +
		"every token claim, and a nonce bound to this chain, this realm and a browser session key.\n\n" +
		"| | |\n| --- | --- |\n" +
		"| Logins | " + strconv.Itoa(logins) + " |\n" +
		"| Identities | " + strconv.Itoa(identities.Size()) + " |\n" +
		"| Sessions opened | " + strconv.Itoa(sessions.Size()) + " |\n" +
		"| Nonces held against replay | " + strconv.Itoa(usedNonces.Size()) + " |\n" +
		"| Linked wallets | " + strconv.Itoa(addrOf.Size()) + " |\n\n" +
		"Identities are hashes of Google's issuer, this app's client ID and the account's subject. " +
		"No email or name is ever read or stored.\n\n" +
		"Key registry: [r/nym-totient000/totient/keys](/r/nym-totient000/totient/keys)\n"
}
