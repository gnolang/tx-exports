// Package sources reports facts for realms that do not know about Kini. It reads
// them directly on chain, so there is no server and no bot to trust. Anyone may
// call Refresh.
package sources

import (
	"strconv"

	"gno.land/r/gnoland/wugnot"
	"gno.land/r/nym-kiniapp001/kini/v0"
	"gno.land/r/sys/users"
	"gno.land/r/sys/validators/v0"
)

// Refresh reads every source and reports the values to Kini.
func Refresh(cur realm) {
	kini.Record(cross(cur), "validators", validatorCount())
	kini.Record(cross(cur), "registered-names", nameCount())
	kini.Record(cross(cur), "wrapped-gnot", wrappedGnot())
}

func validatorCount() string { return strconv.Itoa(len(validators.GetValidators())) }

func nameCount() string { return strconv.Itoa(users.GetReadOnlyNameStore().Size()) }

// wrappedGnot is the WUGNOT supply in whole GNOT.
func wrappedGnot() string { return strconv.FormatInt(wugnot.TotalSupply()/1000000, 10) }

// Render shows what Refresh would report right now.
func Render(_ string) string {
	return "# Kini sources\n\nRead live from other realms:\n\n" +
		"| Fact | Value now | Read from |\n|---|---|---|\n" +
		"| validators | " + validatorCount() + " | [r/sys/validators](/r/sys/validators/v0) |\n" +
		"| registered-names | " + nameCount() + " | [r/sys/users](/r/sys/users) |\n" +
		"| wrapped-gnot | " + wrappedGnot() + " | [r/gnoland/wugnot](/r/gnoland/wugnot) |\n\n" +
		"<gno-button href=\"/r/nym-kiniapp001/sources/v0$help&func=Refresh\" label=\"Report these to Kini\" />\n"
}
