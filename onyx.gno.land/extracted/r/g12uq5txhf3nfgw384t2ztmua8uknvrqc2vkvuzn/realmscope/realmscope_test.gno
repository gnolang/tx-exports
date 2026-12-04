// Unit tests for RealmScope.
//
// These tests drive the internal registry functions directly (explicit
// caller + explicit height), so every rule — including every rejection
// and the score math — is covered without a chain or a wallet.
//
// What they do NOT cover: the thin crossing wrappers (ClaimCurator,
// RegisterRealm, AddFinding, RemoveFinding, RemoveRealm). Those need a
// real transaction context (cur.Previous().IsUserCall()), so they are
// verified on the Onyx testnet instead — see docs/TESTS.md.
//
// Test addresses are real, public, well-formed g1 addresses taken from
// other Onyx realms' public sources. They are fixtures only; no funds
// are involved. The realm path fixtures are the real Gnome Guard realm
// path (public, on the Onyx testnet) and a made-up second path.
//
// Run with: scripts/run-tests.sh  (needs the Gno toolchain + GNOROOT)
package realmscope

import (
	"strings"
	"testing"
)

// Fixture addresses (public, well-formed; distinct values are what matter).
const (
	curatorAddr = "g1manfred47kzduec920z88wfr64ylksmdcedlf5"
	aliceAddr   = "g1zp5ffsaa7q7r2mvnt0f0kd2ym4dr8l2t7vxpnp"
	bobAddr     = "g1e4jarvm80rz800tmw8nvx43j2fq2z9atkya5na"
)

// Fixture realm paths.
const (
	guardPath = "gno.land/r/g12uq5txhf3nfgw384t2ztmua8uknvrqc2vkvuzn/gnomeguard"
	otherPath = "gno.land/r/g1manfred47kzduec920z88wfr64ylksmdcedlf5/example"
)

// setup resets the registry and claims it for curatorAddr.
func setup(t *testing.T) (curator, alice, bob address) {
	resetForTest()
	curator = address(curatorAddr)
	alice = address(aliceAddr)
	bob = address(bobAddr)
	if reason := claimCurator(curator); reason != "" {
		t.Fatalf("setup: claimCurator failed: %s", reason)
	}
	return curator, alice, bob
}

// register adds guardPath as alice registers it for bob. Fails on rejection.
func registerGuard(t *testing.T, alice, bob address) {
	if reason := registerRealm(alice, guardPath, bob, "Gnome Guard vault", 1000); reason != "" {
		t.Fatalf("setup: registerRealm failed: %s", reason)
	}
}

// expectOK fails the test if reason is not "".
func expectOK(t *testing.T, what, reason string) {
	if reason != "" {
		t.Fatalf("%s: expected ok, got rejection: %s", what, reason)
	}
}

// expectReason fails the test if reason is not want.
func expectReason(t *testing.T, what, reason, want string) {
	if reason != want {
		t.Fatalf("%s: expected rejection %q, got %q", what, want, reason)
	}
}

// expectInt fails the test if got != want.
func expectInt(t *testing.T, what string, got, want int64) {
	if got != want {
		t.Fatalf("%s: expected %d, got %d", what, want, got)
	}
}

// addOne records one finding. Fails the test on rejection.
func addOne(t *testing.T, curator address, path, sev, title string) {
	if reason := addFinding(curator, path, sev, title, "detail", 2000, curator); reason != "" {
		t.Fatalf("addFinding %s failed: %s", sev, reason)
	}
}

func TestClaimCuratorFirstWins(t *testing.T) {
	resetForTest()
	curator := address(curatorAddr)
	alice := address(aliceAddr)
	expectOK(t, "first claim", claimCurator(curator))
	expectReason(t, "second claim", claimCurator(alice), "curator already set")
	if !isCurator(curator) {
		t.Fatalf("curator should be curator")
	}
	if isCurator(alice) {
		t.Fatalf("alice should not be curator")
	}
}

func TestRegisterRealm(t *testing.T) {
	_, alice, bob := setup(t)
	// Anyone may register, including a non-curator.
	expectOK(t, "register by alice", registerRealm(alice, guardPath, bob, "Gnome Guard vault", 1000))
	expectInt(t, "realm count", RealmCount(), 1)
	expectInt(t, "score of fresh realm", RealmScore(guardPath), 100)
	expectInt(t, "finding count of fresh realm", RealmFindingCount(guardPath), 0)
	if RealmOwner(guardPath) != bob {
		t.Fatalf("recorded owner should be bob")
	}
	if RealmDescription(guardPath) != "Gnome Guard vault" {
		t.Fatalf("recorded description mismatch")
	}
	expectInt(t, "registered at", RealmRegisteredAt(guardPath), 1000)
}

func TestRegisterRealmValidation(t *testing.T) {
	_, alice, bob := setup(t)
	expectReason(t, "bad prefix", registerRealm(alice, "gno.land/p/foo/bar", bob, "x", 1), "path must start with gno.land/r/")
	expectReason(t, "empty owner", registerRealm(alice, otherPath, address(""), "x", 1), "owner must not be empty")
	expectReason(t, "empty path", registerRealm(alice, "", bob, "x", 1), "path must start with gno.land/r/")
	expectOK(t, "first register", registerRealm(alice, otherPath, bob, "x", 1))
	expectReason(t, "duplicate", registerRealm(alice, otherPath, bob, "x", 1), "realm already registered")
	expectInt(t, "realm count after dup", RealmCount(), 1)
}

func TestAddFindingCuratorOnly(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	expectReason(t, "add by non-curator", addFinding(alice, guardPath, "High", "t", "d", 2000, alice), "only the curator can add findings")
	expectOK(t, "add by curator", addFinding(curator, guardPath, "High", "t", "d", 2000, curator))
	expectInt(t, "finding count", FindingCount(), 1)
}

func TestAddFindingValidation(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	expectReason(t, "unregistered realm", addFinding(curator, otherPath, "High", "t", "d", 2000, curator), "realm is not registered")
	expectReason(t, "bad severity", addFinding(curator, guardPath, "Severe", "t", "d", 2000, curator), "invalid severity (use Critical, High, Medium, Low or Info)")
	expectReason(t, "empty title", addFinding(curator, guardPath, "High", "", "d", 2000, curator), "title must not be empty")
	expectOK(t, "Info severity ok", addFinding(curator, guardPath, "Info", "note", "d", 2000, curator))
	expectInt(t, "score unchanged by Info", RealmScore(guardPath), 100)
}

func TestScoreMath(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "Critical", "c1")
	expectInt(t, "score after Critical", RealmScore(guardPath), 50)
	addOne(t, curator, guardPath, "High", "h1")
	expectInt(t, "score after High", RealmScore(guardPath), 25)
	addOne(t, curator, guardPath, "Medium", "m1")
	expectInt(t, "score after Medium", RealmScore(guardPath), 15)
	addOne(t, curator, guardPath, "Low", "l1")
	expectInt(t, "score after Low", RealmScore(guardPath), 12)
}

func TestScoreFloorZero(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "Critical", "c1")
	addOne(t, curator, guardPath, "Critical", "c2")
	addOne(t, curator, guardPath, "Critical", "c3")
	expectInt(t, "score floored at 0", RealmScore(guardPath), 0)
	expectInt(t, "finding count still 3", RealmFindingCount(guardPath), 3)
}

func TestScoreIsPerRealm(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	expectOK(t, "register second", registerRealm(alice, otherPath, bob, "other", 1000))
	addOne(t, curator, guardPath, "Critical", "c1")
	expectInt(t, "guard score", RealmScore(guardPath), 50)
	expectInt(t, "other score untouched", RealmScore(otherPath), 100)
	expectInt(t, "other findings 0", RealmFindingCount(otherPath), 0)
}

func TestRemoveFindingRestoresScore(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "High", "h1")
	addOne(t, curator, guardPath, "Medium", "m1")
	expectInt(t, "score before removal", RealmScore(guardPath), 65)
	expectOK(t, "remove first finding", removeFinding(curator, guardPath, 0))
	expectInt(t, "score after removing High", RealmScore(guardPath), 90)
	expectInt(t, "findings left", RealmFindingCount(guardPath), 1)
	expectReason(t, "remove out of range", removeFinding(curator, guardPath, 5), "no such finding for this realm")
	expectReason(t, "remove negative", removeFinding(curator, guardPath, -1), "finding index must be >= 0")
	expectReason(t, "remove by non-curator", removeFinding(alice, guardPath, 0), "only the curator can remove findings")
}

func TestRemoveRealmDropsFindings(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "High", "h1")
	expectOK(t, "register second", registerRealm(alice, otherPath, bob, "other", 1000))
	addOne(t, curator, otherPath, "Low", "l1")
	expectReason(t, "remove by non-curator", removeRealm(alice, guardPath), "only the curator can remove realms")
	expectOK(t, "remove realm", removeRealm(curator, guardPath))
	expectInt(t, "realm count", RealmCount(), 1)
	expectInt(t, "score of removed realm", RealmScore(guardPath), -1)
	expectInt(t, "total findings after removal", FindingCount(), 1)
	expectInt(t, "other realm findings kept", RealmFindingCount(otherPath), 1)
	expectReason(t, "remove unregistered", removeRealm(curator, guardPath), "realm is not registered")
}

func TestFindingsListing(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "High", "first")
	addOne(t, curator, guardPath, "Low", "second")
	fs := Findings(guardPath)
	if len(fs) != 2 {
		t.Fatalf("expected 2 findings, got %d", len(fs))
	}
	if fs[0].Title != "first" || fs[0].Severity != "High" {
		t.Fatalf("first finding mismatch: %+v", fs[0])
	}
	if fs[1].Title != "second" || fs[1].Severity != "Low" {
		t.Fatalf("second finding mismatch: %+v", fs[1])
	}
	if fs[0].Reporter != curator {
		t.Fatalf("reporter should be the curator")
	}
	if len(Findings(otherPath)) != 0 {
		t.Fatalf("unregistered realm should have no findings")
	}
	if len(AllFindings()) != 2 {
		t.Fatalf("AllFindings should have 2, got %d", len(AllFindings()))
	}
}

func TestRealmPathsOrder(t *testing.T) {
	_, alice, bob := setup(t)
	expectOK(t, "register guard", registerRealm(alice, guardPath, bob, "g", 1000))
	expectOK(t, "register other", registerRealm(alice, otherPath, bob, "o", 1001))
	paths := RealmPaths()
	if len(paths) != 2 || paths[0] != guardPath || paths[1] != otherPath {
		t.Fatalf("paths in registration order expected, got %v", paths)
	}
}

func TestUnregisteredViews(t *testing.T) {
	_, _, _ = setup(t)
	expectInt(t, "score unregistered", RealmScore(otherPath), -1)
	expectInt(t, "finding count unregistered", RealmFindingCount(otherPath), -1)
	expectInt(t, "registered at unregistered", RealmRegisteredAt(otherPath), -1)
	if RealmOwner(otherPath) != address("") {
		t.Fatalf("owner of unregistered realm should be empty")
	}
	if RealmDescription(otherPath) != "" {
		t.Fatalf("description of unregistered realm should be empty")
	}
}

func TestSanitize(t *testing.T) {
	if sanitize("a`b[c]\nd") != "a'b(c) d" {
		t.Fatalf("sanitize failed: %q", sanitize("a`b[c]\nd"))
	}
	if sanitize("clean text") != "clean text" {
		t.Fatalf("sanitize changed clean text")
	}
}

func TestRenderShowsState(t *testing.T) {
	curator, alice, bob := setup(t)
	registerGuard(t, alice, bob)
	addOne(t, curator, guardPath, "High", "public withdraw without owner check")
	out := Render("")
	if !strings.Contains(out, "RealmScope") {
		t.Fatalf("render should contain project name")
	}
	if !strings.Contains(out, "75") {
		t.Fatalf("render should contain score 75, got:\n%s", out)
	}
	if !strings.Contains(out, "public withdraw without owner check") {
		t.Fatalf("render should contain the finding title")
	}
	if !strings.Contains(out, curatorAddr) {
		t.Fatalf("render should contain the curator address")
	}
	_ = bob
}

func TestRenderEscapesFreeText(t *testing.T) {
	curator, alice, bob := setup(t)
	expectOK(t, "register with hostile desc", registerRealm(alice, guardPath, bob, "x`[evil]\nnewline", 1000))
	addOne(t, curator, guardPath, "Low", "t`itle")
	out := Render("")
	if strings.Contains(out, "`[evil]") {
		t.Fatalf("render must not contain raw backtick/bracket free text")
	}
	if !strings.Contains(out, "x'(evil)") {
		t.Fatalf("render should contain sanitized description, got:\n%s", out)
	}
}
