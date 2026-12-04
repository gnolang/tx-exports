package hello

import (
	"chain"
	"strings"
	"testing"
)

func TestSign(cur realm, t *testing.T) {
	alice := address("g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p")
	testing.SetOriginCaller(alice)
	testing.SetOriginSend(chain.Coins{{"ugnot", 1000}})
	testing.SetHeight(42)
	testing.SetRealm(testing.NewUserRealm(alice))

	digest := Sign(cross(cur), "hi")
	if len(digest) != 64 {
		t.Fatalf("want 64-char hex digest, got %q", digest)
	}
	out := Render("")
	if !strings.Contains(out, "hi (block 42") || !strings.Contains(out, "sent 1000ugnot") {
		t.Fatalf("unexpected render:\n%s", out)
	}
}
