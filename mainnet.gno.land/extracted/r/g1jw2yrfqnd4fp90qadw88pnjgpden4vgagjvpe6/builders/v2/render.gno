// Package builders is a signpost on mainnet. Builders v2 ran only on the Onyx testnet;
// on mainnet, Gild starts at builders/v3. The live gild/v2 page links here, so this
// page points readers to the right place instead of "Package Not Found".
package builders

// Render points to the live realm.
func Render(path string) string {
	return "# Builders v2 is testnet-only\n\n" +
		"On Gno.land mainnet, use [builders/v3](/r/g1jw2yrfqnd4fp90qadw88pnjgpden4vgagjvpe6/builders/v3), the Builders directory: profiles of people with paid work on Gild.\n\n" +
		"This version ran only on the Onyx testnet. The mainnet record starts fresh at gild/v2.\n\n" +
		"[Open the app](https://gild.bar/app) · [Source and docs](https://github.com/thesithunyein/gild)\n"
}
