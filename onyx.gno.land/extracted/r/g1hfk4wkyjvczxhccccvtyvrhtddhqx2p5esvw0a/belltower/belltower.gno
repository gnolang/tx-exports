// Package belltower is a Belfry demo realm. Its page changes three ways:
//
//   - a call to Ring moves the count, which sits on the same line as the
//     current block height; the height moves every block and must not ring a
//     watcher, the count must;
//   - every new block moves that height and nothing else;
//   - a call to a different realm, bellrope, changes the rope reading printed
//     here, with no call to belltower at all.
//
// Belltower knows nothing about Belfry.
package belltower

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/r/g1hfk4wkyjvczxhccccvtyvrhtddhqx2p5esvw0a/bellrope"
)

var rings int

// Ring rings the bell once. Anyone may call it.
func Ring(cur realm) {
	rings++
}

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Belltower\n\n")
	b.WriteString("A Belfry demo realm. The count below shares its line with the block height; the rope reading comes from another realm, `bellrope`.\n\n")
	b.WriteString("## Bell\n\n")
	b.WriteString("Rings: " + strconv.Itoa(rings) + " · read at block " + strconv.FormatInt(runtime.ChainHeight(), 10) + "\n\n")
	b.WriteString("## Rope\n\n")
	if r := bellrope.Reading(); r != "" {
		b.WriteString("The rope reads: " + r + "\n")
	} else {
		b.WriteString("_The rope is slack._\n")
	}
	return b.String()
}
