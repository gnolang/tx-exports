package ariadne

import (
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// Note: the realm's init() captures the deploying user as owner, but in
// gno test the init context is the test runner. Each test resets
// owner / indexer explicitly through resetRegistry so the behavior
// under test is isolated from how init was reached.

func resetRegistry(owner, idx address) {
	packages = avl.NewTree()
	importedBy = avl.NewTree()
	families = avl.NewTree()
	followers = avl.NewTree()
	following = avl.NewTree()
	ownerAddr = owner
	indexerAddr = idx
	totalPackages = 0
	totalLinks = 0
	lastSyncedBlock = 0
}

func TestUpsertAndGetPackage(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	Upsert(cross(cur),
		"gno.land/p/nt/avl/v1",
		"package",
		"chain,gno.land/p/nt/avl/v0",
		alice.String(),
		100,
	)

	p, ok := getPackage("gno.land/p/nt/avl/v1")
	uassert.True(t, ok, "package stored")
	uassert.Equal(t, "gno.land/p/nt/avl", p.Family)
	uassert.Equal(t, 1, p.Version)
	uassert.Equal(t, 2, len(p.Imports))
	uassert.Equal(t, "chain", p.Imports[0])
	uassert.Equal(t, "gno.land/p/nt/avl/v0", p.Imports[1])
	uassert.Equal(t, alice.String(), p.Deployer.String())
	uassert.Equal(t, int64(1), totalPackages)
	uassert.Equal(t, int64(2), totalLinks)

	uassert.Equal(t, 1, importerCount("chain"))
	uassert.Equal(t, 1, importerCount("gno.land/p/nt/avl/v0"))

	f, ok := getFamily("gno.land/p/nt/avl")
	uassert.True(t, ok, "family stored")
	uassert.Equal(t, 1, f.Latest)
	uassert.Equal(t, 1, len(f.Versions))
}

func TestUpsertIdempotentAndStaleEdges(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	Upsert(cross(cur),
		"gno.land/r/foo/bar",
		"realm",
		"gno.land/p/old/a/v0,gno.land/p/old/b/v0",
		alice.String(), 10,
	)
	uassert.Equal(t, int64(2), totalLinks)

	Upsert(cross(cur),
		"gno.land/r/foo/bar",
		"realm",
		"gno.land/p/new/a/v0",
		alice.String(), 20,
	)
	uassert.Equal(t, int64(1), totalPackages, "package not double-counted")
	uassert.Equal(t, int64(1), totalLinks, "stale edges removed")
	uassert.Equal(t, 0, importerCount("gno.land/p/old/a/v0"))
	uassert.Equal(t, 0, importerCount("gno.land/p/old/b/v0"))
	uassert.Equal(t, 1, importerCount("gno.land/p/new/a/v0"))
}

func TestUpsertRejectsNonIndexer(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	mallory := testutils.TestAddress("mallory")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(mallory))

	uassert.AbortsWithMessage(t, cur, "ariadne: not indexer", func() {
		Upsert(cross(cur), "gno.land/p/x/v0", "package", "chain", mallory.String(), 1)
	})
}

func TestSetIndexerOwnerOnly(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	mallory := testutils.TestAddress("mallory")
	resetRegistry(alice, address(""))

	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "ariadne: not owner", func() {
		SetIndexer(cross(cur), mallory)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	SetIndexer(cross(cur), alice)
	uassert.Equal(t, alice.String(), indexerAddr.String())
}

func TestUpsertInputValidation(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	cases := []struct {
		name, path, kind, imports, expect string
	}{
		{"empty path", "", "package", "", "ariadne: invalid path length"},
		{"bad prefix", "example.com/x", "package", "", "ariadne: path must start with gno.land/"},
		{"bad kind", "gno.land/p/x", "module", "", "ariadne: kind must be \"package\" or \"realm\""},
		{"empty import entry", "gno.land/p/x", "package", "chain,,strings", "ariadne: empty import entry"},
		{"long import path", "gno.land/p/x", "package", "gno.land/" + repeatA(300), "ariadne: import path too long"},
	}
	for _, c := range cases {
		path, kind, imports, msg := c.path, c.kind, c.imports, c.expect
		uassert.AbortsWithMessage(t, cur, msg, func() {
			Upsert(cross(cur), path, kind, imports, alice.String(), 1)
		}, c.name)
	}
}

func TestSetSyncedBlockMonotonic(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetRegistry(alice, alice)
	testing.SetRealm(testing.NewUserRealm(alice))

	SetSyncedBlock(cross(cur), 100)
	uassert.Equal(t, int64(100), lastSyncedBlock)
	SetSyncedBlock(cross(cur), 50)
	uassert.Equal(t, int64(100), lastSyncedBlock, "monotonic: older height ignored")
	SetSyncedBlock(cross(cur), 150)
	uassert.Equal(t, int64(150), lastSyncedBlock)
}

func repeatA(n int) string {
	buf := make([]byte, n)
	for i := range buf {
		buf[i] = 'a'
	}
	return string(buf)
}
