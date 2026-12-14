// Package demos is the registrar for the BreakIt demo bounties.
// Read this file to see exactly which check each bounty runs.
package demos

import (
	"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos"
	breakit "gno.land/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1"
)

var ids []uint64

// Setup registers the four demo bounties once. Anyone may call it; it
// can only ever run once and only registers the fixed checks below.
func Setup(cur realm) {
	if len(ids) > 0 {
		panic("demos already registered")
	}
	n := int64(breakit.MinNoticeBlocks)
	ids = append(ids, breakit.Register(cross(cur), demos.CheckParseRoundTrip,
		"Number parser round-trip",
		"Write a number of up to 30 digits, parse it with ParseU64, print it back with FormatU64: you get the same number (leading zeros ignored).",
		"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos.CheckParseRoundTrip", 30, n, false))
	ids = append(ids, breakit.Register(cross(cur), demos.CheckAddReportsOverflow,
		"Safe add catches every overflow",
		"For input a,b (two int64 numbers), AddI64 reports ok only when a+b really fits in an int64.",
		"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos.CheckAddReportsOverflow", 41, n, false))
	ids = append(ids, breakit.Register(cross(cur), demos.CheckHexNeverCrashes,
		"Hex decoder never crashes",
		"DecodeHex never crashes, whatever text you give it. A crash counts as a break on this bounty.",
		"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos.CheckHexNeverCrashes", 64, n, true))
	ids = append(ids, breakit.Register(cross(cur), demos.CheckB64RoundTrip,
		"Base64 round-trip (control)",
		"Standard base64: decoding what you encoded gives back exactly the same bytes. This one should never break.",
		"gno.land/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos.CheckB64RoundTrip", 256, n, false))
}

func Render(path string) string {
	out := "# BreakIt demo bounties\n\nThis realm registered the demo bounties on [the BreakIt hub](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1). Open the Source tab to read exactly which check each one runs: they all live in [the demos package](/p/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/demos).\n\n"
	if len(ids) == 0 {
		return out + "Not set up yet.\n"
	}
	for _, id := range ids {
		s := ""
		switch id - ids[0] {
		case 0:
			s = "number parser"
		case 1:
			s = "safe add"
		case 2:
			s = "hex decoder (crash counts)"
		case 3:
			s = "base64 control"
		}
		out += "- [Bounty " + itoa(id) + ": " + s + "](/r/g13aewju833yapzephy5wk4kn6d5wxxuwuh7rn0p/breakit/v1:bounty/" + itoa(id) + ")\n"
	}
	return out
}

func itoa(n uint64) string {
	if n == 0 {
		return "0"
	}
	b := []byte{}
	for n > 0 {
		b = append([]byte{byte('0' + n%10)}, b...)
		n /= 10
	}
	return string(b)
}
