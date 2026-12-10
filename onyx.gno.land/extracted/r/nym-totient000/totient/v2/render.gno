package totient

import "strconv"

// Render is the realm's public page.
func Render(path string) string {
	return "# Totient (v2)\n\n" +
		"Google sign-in, verified on chain. This realm checks the RS256 signature with `crypto/modexp`, " +
		"every token claim, and a nonce bound to this chain, this realm and a browser session key.\n\n" +
		"| | |\n| --- | --- |\n" +
		"| Logins | " + strconv.Itoa(logins) + " |\n" +
		"| Identities | " + strconv.Itoa(identities.Size()) + " |\n" +
		"| Live or unpruned sessions | " + strconv.Itoa(sessions.Size()) + " |\n" +
		"| Nonces held against replay | " + strconv.Itoa(usedNonces.Size()) + " |\n" +
		"| Linked wallets | " + strconv.Itoa(links.Size()) + " |\n" +
		"| Expired entries pruned | " + strconv.Itoa(pruned) + " |\n\n" +
		"Identities are hashes of Google's issuer, this app's client ID and the account's subject (`sub`). " +
		"No email, name or photo is read or stored, but `sub` is public in each login transaction, " +
		"so identities are pseudonymous, not anonymous.\n\n" +
		"A wallet link needs a Google sign-in made for that wallet, sent by the wallet, and lasts 90 days.\n\n" +
		"Key registry: [r/nym-totient000/totient/keys/v2](/r/nym-totient000/totient/keys/v2)\n"
}
