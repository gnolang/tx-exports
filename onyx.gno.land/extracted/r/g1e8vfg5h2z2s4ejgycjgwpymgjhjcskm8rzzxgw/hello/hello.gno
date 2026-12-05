package hello

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	valopers "gno.land/r/gnops/valopers"
)

var greeted int

func Greet(cur realm) {
	greeted++
}

// hasValoper reports whether addr has a valoper profile, without panicking.
// valopers.GetByAddr panics on a missing address and a cross-realm panic
// cannot be recovered, so we ask the realm's own Render first.
func hasValoper(addr address) bool {
	out := valopers.Render(addr.String())
	return !strings.HasPrefix(out, "unknown address") && !strings.HasPrefix(out, "invalid address")
}

func Render(_ string) string {
	return ufmt.Sprintf("hello from Gno RPC Atlas (greeted %d times, height %d)", greeted, runtime.ChainHeight())
}
