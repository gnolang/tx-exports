// Package gatevictim is a TEST ONLY realm for the day-1 gate (T-01..T-05).
// Bump mutates state and then, if fail is true, panics with an
// ANTIBODY-formatted message, mimicking a guard rejection after fn ran.
package gatevictim

import (
	"chain/runtime"
	"strconv"

	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/gatepkg"
)

var count int

func Bump(cur realm, fail bool) {
	count++
	if fail {
		panic("ANTIBODY:INVARIANT:gate-solvency:count=" + strconv.Itoa(count))
	}
}

func Count() int { return count }

// InfoJSON is the T-05 probe: a JSON string read through vm/qeval.
func InfoJSON() string {
	data := `{"count":` + strconv.Itoa(count) + `,"note":` + gatepkg.Quote(`TEST ONLY "gate" realm`) + `}`
	return gatepkg.JSONEnvelope(runtime.ChainHeight(), data)
}

func Render(_ string) string {
	return "# Gate victim (TEST ONLY)\n\ncount: " + strconv.Itoa(count) + "\n"
}
