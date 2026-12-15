// Package gild is a signpost on mainnet. Gild v1 ran only on the Onyx testnet;
// on mainnet, Gild starts at gild/v2. The live gild/v2 page links here, so this
// page points readers to the right place instead of "Package Not Found".
package gild

// Render points to the live realm.
func Render(path string) string {
	return "# Gild v1 is testnet-only\n\n" +
		"On Gno.land mainnet, use [gild/v2](/r/g1jw2yrfqnd4fp90qadw88pnjgpden4vgagjvpe6/gild/v2), the Gild board.\n\n" +
		"This version ran only on the Onyx testnet. The mainnet record starts fresh at gild/v2.\n\n" +
		"[Open the app](https://gild.bar/app) · [Source and docs](https://github.com/thesithunyein/gild)\n"
}
