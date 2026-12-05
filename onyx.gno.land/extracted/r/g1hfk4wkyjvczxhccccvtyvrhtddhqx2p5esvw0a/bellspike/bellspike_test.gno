package bellspike

import (
	"chain"
	"strings"
	"testing"
)

func TestPostAndRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(chain.PackageAddress("gno.land/r/test/alice")))
	if !strings.Contains(Render(""), "No notices yet") {
		t.Fatal("expected empty state")
	}
	Post(cross(cur), "first ale poured")
	out := Render("")
	if !strings.Contains(out, "#1 first ale poured") {
		t.Fatalf("notice missing from render:\n%s", out)
	}
}
