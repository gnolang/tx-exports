// Package home is a Noren Phase 0 test page, deployed from a web page in the
// same transaction that registered its name.
package home

import "gno.land/r/nym-noren001/spike/tiphub"

var owner = address("g15xvy5ahp06k54q3acne7z4vlsee9h6ec2yf8ey")

// Render shows the page and the hub's tip block.
func Render(_ string) string {
	return "# Noren fan page\n\n" + tiphub.PageBlocks(owner.String()) + "\n\n[Tip 0.5 GNOT](/r/nym-noren001/spike/tiphub$help&func=Tip&page=" + owner.String() + "&.send=500000ugnot)"
}
