package tavern_smoke

import (
	"chain"
	"testing"
)

func TestCounterAndRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/smoke_patron")))
	if got := Render(""); got != "# Tavern Smoke\n\nCounter: 0\n" {
		t.Fatalf("initial Render = %q", got)
	}
	if got := Increment(cross(cur)); got != 1 {
		t.Fatalf("first Increment = %d, want 1", got)
	}
	if got := Increment(cross(cur)); got != 2 {
		t.Fatalf("second Increment = %d, want 2", got)
	}
	if got := Render(""); got != "# Tavern Smoke\n\nCounter: 2\n" {
		t.Fatalf("updated Render = %q", got)
	}
}
