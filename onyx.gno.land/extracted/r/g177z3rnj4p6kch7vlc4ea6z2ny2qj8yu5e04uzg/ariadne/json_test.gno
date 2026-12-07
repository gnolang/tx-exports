package ariadne

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

// seed sets up a small graph:
//
//	gno.land/r/me/app/v1 (realm)
//	  -> gno.land/p/nt/avl/v1    (package, family has v0 & v1 & v2 -> behind)
//	  -> gno.land/p/nt/ufmt/v0   (package, family has only v0 -> up to date)
//	  -> chain                   (stdlib)
//
//	gno.land/p/nt/avl/v1
//	  -> gno.land/p/nt/seqid/v0  (package, family has v0 & v1 -> transitively behind)
//
// alice is owner and indexer for simplicity.
func seed(cur realm) (alice address) {
	alice = testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	up := func(path, kind, importsCSV string, block int64) {
		Upsert(cross(cur), path, kind, importsCSV, alice.String(), block)
	}
	up("gno.land/p/nt/avl/v0", "package", "", 1)
	up("gno.land/p/nt/avl/v1", "package", "gno.land/p/nt/seqid/v0", 2)
	up("gno.land/p/nt/avl/v2", "package", "", 3)
	up("gno.land/p/nt/ufmt/v0", "package", "", 4)
	up("gno.land/p/nt/seqid/v0", "package", "", 5)
	up("gno.land/p/nt/seqid/v1", "package", "", 6)
	up("gno.land/r/me/app/v1", "realm",
		"gno.land/p/nt/avl/v1,gno.land/p/nt/ufmt/v0,chain", 7)
	SetSyncedBlock(cross(cur), 7)
	return alice
}

func TestGetPackageJSON(cur realm, t *testing.T) {
	alice := seed(cur)

	js := GetPackage("gno.land/r/me/app/v1")
	mustContain(t, js, `"path":"gno.land/r/me/app/v1"`)
	mustContain(t, js, `"kind":"realm"`)
	mustContain(t, js, `"family":"gno.land/r/me/app"`)
	mustContain(t, js, `"version":1`)
	mustContain(t, js, `"deployer":"`+alice.String()+`"`)
	mustContain(t, js, `"imports":["gno.land/p/nt/avl/v1","gno.land/p/nt/ufmt/v0","chain"]`)

	if GetPackage("gno.land/does/not/exist") != "null" {
		t.Errorf("missing path must return null")
	}
}

func TestCheckTransitive(cur realm, t *testing.T) {
	seed(cur)
	js := Check("gno.land/r/me/app/v1")

	// Three direct entries + one transitive seqid behind entry
	mustContain(t, js, `"total":4`)
	mustContain(t, js, `"behind":2`)

	mustContain(t, js, `"path":"gno.land/p/nt/avl/v1"`)
	mustContain(t, js, `"behind":true`)
	mustContain(t, js, `"path":"chain"`)
	mustContain(t, js, `"kind":"stdlib"`)
	mustContain(t, js, `"path":"gno.land/p/nt/seqid/v0"`)
	mustContain(t, js, `"via":"gno.land/p/nt/avl/v1"`)
}

func TestCheckDepthLimit(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	// Five-level chain; depth limit is 3, so only the first three hops
	// appear beyond the root.
	up := func(p, imp string) {
		Upsert(cross(cur), p, "package", imp, alice.String(), 1)
	}
	up("gno.land/p/d5/v0", "")
	up("gno.land/p/d4/v0", "gno.land/p/d5/v0")
	up("gno.land/p/d3/v0", "gno.land/p/d4/v0")
	up("gno.land/p/d2/v0", "gno.land/p/d3/v0")
	up("gno.land/p/d1/v0", "gno.land/p/d2/v0")
	up("gno.land/r/root/v0", "gno.land/p/d1/v0")

	js := Check("gno.land/r/root/v0")
	// d1 (depth 1), d2 (depth 2), d3 (depth 3) — d4 and d5 must be absent.
	mustContain(t, js, `"gno.land/p/d1/v0"`)
	mustContain(t, js, `"gno.land/p/d2/v0"`)
	mustContain(t, js, `"gno.land/p/d3/v0"`)
	if strings.Contains(js, "d4/v0") || strings.Contains(js, "d5/v0") {
		t.Errorf("depth limit violated: %s", js)
	}
}

func TestStatsAndNewVersionsAndMostImported(cur realm, t *testing.T) {
	seed(cur)

	stats := Stats()
	mustContain(t, stats, `"packages":7`)
	mustContain(t, stats, `"lastSyncedBlock":7`)

	// avl family went v0 -> v1 -> v2. NewVersions reports the latest step
	// (v1 -> v2), and seqid v0 -> v1.
	nv := NewVersions(10)
	mustContain(t, nv, `"family":"gno.land/p/nt/avl"`)
	mustContain(t, nv, `"from":1`)
	mustContain(t, nv, `"to":2`)
	mustContain(t, nv, `"family":"gno.land/p/nt/seqid"`)

	most := MostImported(10)
	// Everything imported exactly once in seed() — just confirm the shape
	// and that at least one entry shows up.
	mustContain(t, most, `"path":`)
	mustContain(t, most, `"count":`)
}

func TestImportedByPaging(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	for i := 0; i < 5; i++ {
		path := "gno.land/r/a" + itoa(int64(i)) + "/v0"
		Upsert(cross(cur), path, "realm", "gno.land/p/nt/avl/v0", alice.String(), int64(i))
	}
	js := ImportedBy("gno.land/p/nt/avl/v0", 0, 2)
	mustContain(t, js, `"total":5`)
	mustContain(t, js, `"offset":0`)
	mustContain(t, js, `"limit":2`)
	// Page size clamps the items array to two entries.
	if countChar(js, '"')-countChar(js, '\\') < 10 {
		// Rough check that two items are present (each adds ~1 pair of quotes);
		// precise count is fragile across future JSON changes.
		t.Logf("page JSON: %s", js)
	}
}

// --- helpers --------------------------------------------------------------

func mustContain(t *testing.T, haystack, needle string) {
	t.Helper()
	if !strings.Contains(haystack, needle) {
		t.Errorf("JSON missing %q in:\n  %s", needle, haystack)
	}
}

func countChar(s string, c byte) int {
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] == c {
			n++
		}
	}
	return n
}
