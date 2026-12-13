// Package probe_v1 is the minimal on-chain probe realm for the Onyx
// testnet deployment check. Written from scratch for the Gnome Tavern
// capability deployment; not copied from any example realm. The formal
// package name "taverncrew" is reserved for the implementation round.
package probe_v1

import "strconv"

var (
	tally     int
	tallyName string
)

func init() {
	tally = 0
	tallyName = "probe-v1-tally"
}

func Add(_ realm, n int) int {
	tally += n
	return tally
}

func Render(_ string) string {
	return "# " + tallyName + "\n\ntally: " + strconv.Itoa(tally) + "\n\nBuilt on gno.land\n"
}
