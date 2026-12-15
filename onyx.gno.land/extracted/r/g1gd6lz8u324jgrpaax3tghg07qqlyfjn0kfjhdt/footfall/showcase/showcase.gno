// Package showcase is a tiny realm that embeds Footfall, to show how any
// realm can display live, verifiable traction by importing it: one line per
// realm, read straight from the Footfall registry on every render.
package showcase

import (
	"strconv"
	"strings"

	"gno.land/r/g1gd6lz8u324jgrpaax3tghg07qqlyfjn0kfjhdt/footfall/v2"
)

// tracked are the realms this page shows, as network and path.
var tracked = [][2]string{
	{"onyx", "gno.land/r/gnoland/wugnot"},
	{"mainnet", "gno.land/r/gnoswap/router"},
	{"mainnet", "gno.land/r/gnoswap/gns"},
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Footfall showcase\n\n")
	b.WriteString("This realm imports `footfall` and renders each badge live, with the monthly active users ")
	b.WriteString("of the last snapshots as a trend line. The code is one import and one call per realm:\n\n")
	b.WriteString("    footfall.BadgeOn(\"mainnet\", \"gno.land/r/gnoswap/router\")\n\n")
	for _, t := range tracked {
		b.WriteString("### " + strings.TrimPrefix(t[1], "gno.land") + " (" + t[0] + ")\n\n")
		b.WriteString(footfall.BadgeOn(t[0], t[1]) + "\n\n")
		if line := sparkline(footfall.MAUs(t[0], t[1], 8)); line != "" {
			b.WriteString("Monthly active, last snapshots: `" + line + "`\n\n")
		}
	}
	return b.String()
}

// sparkline draws a series as block characters, then its last value.
func sparkline(v []int64) string {
	if len(v) < 2 {
		return ""
	}
	bars := []string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}
	lo, hi := v[0], v[0]
	for _, x := range v {
		if x < lo {
			lo = x
		}
		if x > hi {
			hi = x
		}
	}
	var b strings.Builder
	for _, x := range v {
		i := 0
		if hi > lo {
			i = int((x - lo) * 7 / (hi - lo))
		}
		b.WriteString(bars[i])
	}
	return b.String() + " " + strconv.FormatInt(v[len(v)-1], 10)
}
