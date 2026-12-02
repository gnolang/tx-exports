package hireling

import (
	"strings"
	"testing"
)

// v0 cannot pay coins back, so every page must start with this warning.
func TestRenderWarnsOnEveryPath(t *testing.T) {
	const want = "**Test deployment (v0). Coins sent to this realm cannot be withdrawn. Use only small amounts of testnet GNOT.**"
	paths := []string{
		"",
		"agent/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj",
		"voucher/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj",
		"job/1",
		"unknown/path?x=1",
	}
	for _, path := range paths {
		if got := Render(path); !strings.HasPrefix(got, want+"\n\n") {
			t.Errorf("Render(%q) does not start with the v0 warning: %q", path, got)
		}
	}
}
