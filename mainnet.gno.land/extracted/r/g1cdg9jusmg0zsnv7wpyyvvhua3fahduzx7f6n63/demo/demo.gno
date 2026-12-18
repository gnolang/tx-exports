package demo

import (
	"chain"
	"strconv"
)

var emitted int64

// Emits a public synthetic event, not a token transfer.
func EmitDemo(cur realm, reference string) int64 {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("direct wallet call required")
	}
	if len(reference) < 1 || len(reference) > 80 || emitted == 9223372036854775807 {
		panic("invalid demo reference or counter exhausted")
	}
	for _, c := range reference {
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
			panic("invalid demo reference")
		}
	}
	emitted++
	chain.Emit("DemoEvent", "reference", reference, "sender", cur.Previous().Address().String(), "sequence", strconv.FormatInt(emitted, 10))
	return emitted
}

func Render(_ string) string {
	return "# Relaybase Demo\n\nSynthetic events emitted: " + strconv.FormatInt(emitted, 10)
}
