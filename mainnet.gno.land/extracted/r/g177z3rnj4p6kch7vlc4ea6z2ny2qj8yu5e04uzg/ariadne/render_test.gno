package ariadne

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// renderSeed mirrors the json_test seed but is declared here so render
// tests do not depend on json_test ordering.
func renderSeed(cur realm) address {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	up := func(path, kind, imports string, block int64) {
		Upsert(cross(cur), path, kind, imports, alice.String(), block)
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

func TestRenderHome(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("")
	uassert.True(t, strings.Contains(out, "# Ariadne"), "title present")
	uassert.True(t, strings.Contains(out, "## New versions"), "new versions header")
	uassert.True(t, strings.Contains(out, "## Most imported"), "most imported header")
	// seqid family stepped v0 -> v1
	uassert.True(t, strings.Contains(out, "gno.land/p/nt/seqid"), "seqid in new versions")
	// avl family stepped v1 -> v2
	uassert.True(t, strings.Contains(out, "gno.land/p/nt/avl"), "avl in new versions")
}

func TestRenderPackage(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("pkg/gno.land/p/nt/avl/v1")
	// v1 is behind v2 — outdated notice must appear
	uassert.True(t, strings.Contains(out, "Newer version: v2"), "outdated notice")
	uassert.True(t, strings.Contains(out, "## Imports"), "imports header")
	uassert.True(t, strings.Contains(out, "gno.land/p/nt/seqid/v0"), "seqid listed as import")
	uassert.True(t, strings.Contains(out, "## Imported by"), "imported-by header")
	uassert.True(t, strings.Contains(out, "## Version family"), "family section")
	uassert.True(t, strings.Contains(out, "you are here"), "current-version marker")
}

func TestRenderPackageUpToDate(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("pkg/gno.land/p/nt/avl/v2")
	// v2 is latest — must NOT carry a newer-version notice
	uassert.False(t, strings.Contains(out, "Newer version:"), "no notice for latest")
}

func TestRenderCheck(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("check/gno.land/r/me/app/v1")
	// Three direct imports + one transitive (seqid/v0 via avl/v1).
	uassert.True(t, strings.Contains(out, "# Check: gno.land/r/me/app/v1"), "check title")
	uassert.True(t, strings.Contains(out, "of 4 imports behind"), "summary count")
	uassert.True(t, strings.Contains(out, "behind → v2"), "avl marked behind")
	uassert.True(t, strings.Contains(out, "through"), "via column populated")
	uassert.True(t, strings.Contains(out, "stdlib"), "chain marked stdlib")
}

func TestRenderFamily(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("family/gno.land/p/nt/avl")
	uassert.True(t, strings.Contains(out, "# Family: gno.land/p/nt/avl"), "family title")
	uassert.True(t, strings.Contains(out, "v0"), "lists v0")
	uassert.True(t, strings.Contains(out, "v1"), "lists v1")
	uassert.True(t, strings.Contains(out, "v2"), "lists v2")
}

func TestRenderUnknownPackage(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("pkg/gno.land/p/none/v0")
	uassert.True(t, strings.Contains(out, "Not indexed"), "not-indexed notice for pkg")
}

func TestRenderUnknownFamily(cur realm, t *testing.T) {
	renderSeed(cur)
	out := Render("family/gno.land/p/none")
	uassert.True(t, strings.Contains(out, "Unknown family"), "unknown family notice")
}
