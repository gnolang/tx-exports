package ariadne

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// TestRenderSample prints every route's output so a human reviewer can
// eyeball formatting without spinning up gnodev. Run with `gno test -v .`
// and read the log; the test itself only asserts that each call
// produced non-empty output.
func TestRenderSample(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	up := func(p, k, imp string, b int64) {
		Upsert(cross(cur), p, k, imp, alice.String(), b)
	}
	up("gno.land/p/nt/avl/v0", "package", "", 1)
	up("gno.land/p/nt/avl/v1", "package", "gno.land/p/nt/seqid/v0", 2)
	up("gno.land/p/nt/avl/v2", "package", "", 3)
	up("gno.land/p/nt/seqid/v0", "package", "", 5)
	up("gno.land/p/nt/seqid/v1", "package", "", 6)
	up("gno.land/r/me/app/v1", "realm",
		"gno.land/p/nt/avl/v1,chain", 7)
	SetSyncedBlock(cross(cur), 7)

	for _, path := range []string{
		"",
		"pkg/gno.land/r/me/app/v1",
		"check/gno.land/r/me/app/v1",
		"family/gno.land/p/nt/avl",
	} {
		out := Render(path)
		if len(out) == 0 {
			t.Errorf("Render(%q) returned empty string", path)
		}
		t.Logf("\n========== Render(%q) ==========\n%s\n", path, out)
	}
}
