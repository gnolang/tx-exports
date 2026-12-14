// Package home is Reclaim's gnoweb landing page.
package home

import (
	"strconv"
	"strings"

	"gno.land/p/nym-deleo123/reclaim/size"
	"gno.land/r/nym-deleo123/reclaim/index"
	"gno.land/r/nym-deleo123/reclaim/registry"
)

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Reclaim\n\n")
	b.WriteString("## Your storage deposit is yours.\n\n")
	b.WriteString("Every byte you add to a realm locks some of your GNOT as a storage deposit. ")
	b.WriteString("When those bytes are deleted, the chain refunds **whoever signs the delete**, not whoever paid. ")
	b.WriteString("So if a moderator or an admin deletes your data, they get your deposit.\n\n")
	b.WriteString("Reclaim fixes that:\n\n")
	b.WriteString("- **See** how much GNOT you have locked, and where.\n")
	b.WriteString("- **Stop** other people collecting refunds for deposits you paid.\n")
	b.WriteString("- **Get it back** in one click.\n\n")

	realms, reclaims, records, bytes := registry.Stats()
	run, height, hash, graded := index.Latest()
	b.WriteString("| Fair realms registered | Reclaims | Records released | Est. deposits freed | Realms graded |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(realms) + " | " + strconv.Itoa(reclaims) + " | " + strconv.Itoa(records) + " | ≈ " +
		size.FormatGNOT(size.Deposit(bytes, size.DefaultPriceUgnotPerByte)) + " | " + strconv.Itoa(graded) + " |\n\n")
	b.WriteString("_Deposit figures here are estimated from byte counts at the default price (100 ugnot per byte). ")
	b.WriteString("Exact per-address numbers come from chain events in the Reclaim web app._\n\n")
	if run != "" {
		b.WriteString("Latest Fair Realm Index: run " + run + " at block " + strconv.FormatInt(height, 10) + ", report hash `" + hash + "`.\n\n")
	}

	b.WriteString("## Try it\n\n")
	b.WriteString("1. Post in [Unfairbook](/r/nym-deleo123/reclaim/demo/unfairbook), then let someone become a moderator and delete it. They receive your deposit.\n")
	b.WriteString("2. Post in [Fairbook](/r/nym-deleo123/reclaim/demo/fairbook). Moderators can only hide it. [Reclaim](/r/nym-deleo123/reclaim/demo/fairbook$help&func=Reclaim&max=50) and your GNOT comes back.\n")
	b.WriteString("3. See Deposit Terms with expiry on the [Expiring Board](/r/nym-deleo123/reclaim/demo/expiringboard).\n")
	b.WriteString("4. Preview [the hostile Greeter](/r/nym-deleo123/reclaim/demo/drain) with Deposit Guard before you sign.\n\n")

	b.WriteString("## Explore\n\n")
	b.WriteString("- [Registry](/r/nym-deleo123/reclaim/registry): fair realms and their Deposit Terms\n")
	b.WriteString("- [Fair Realm Index](/r/nym-deleo123/reclaim/index): grades for every realm\n")
	b.WriteString("- [Make your realm fair in 5 lines](/p/nym-deleo123/reclaim/owned)\n")
	return b.String()
}
