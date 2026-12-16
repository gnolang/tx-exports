package almanac

import (
	"strconv"
	"strings"
	"testing"
)

// Test clock starts at 1234567890 in every test; realm state persists
// across tests in a package run, so each test uses distinct times and
// captures returned ids instead of assuming them.

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1skl80cuz8zq3lul9pgz5pc35l2pfzgxgfpsqkx")
)

func digest(c string) string { return strings.Repeat(c, 64) }

func mustPanic(t *testing.T, what string, fn func()) {
	if err := revive(fn); err == nil {
		t.Fatalf("%s: expected panic", what)
	} else {
		t.Log(what, err)
	}
}

func TestPostAndReads(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), 1234567800, 214, digest("a"))
	if id == 0 {
		t.Fatalf("root id must not be 0")
	}
	if got := RootAt(1234567800); got != id {
		t.Fatalf("RootAt = %d, want %d", got, id)
	}
	if got := ValueOf(id); got != 214 {
		t.Fatalf("ValueOf = %d, want 214", got)
	}
	if got := ObservedAt(id); got != 1234567800 {
		t.Fatalf("ObservedAt = %d, want 1234567800", got)
	}
	if got := CallerOf(id); got != alice.String() {
		t.Fatalf("CallerOf = %s, want %s", got, alice.String())
	}
	if got := DigestOf(id); got != digest("a") {
		t.Fatalf("DigestOf mismatch")
	}
}

func TestDuplicateRaceFirstWins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), 1234566900, 220, digest("b"))
	before := EntryCount()
	// Second caller racing for the same exact time loses.
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "duplicate post", func() { Post(cross(cur), 1234566900, 999, digest("c")) })
	if got := RootAt(1234566900); got != id {
		t.Fatalf("RootAt changed after duplicate: %d != %d", got, id)
	}
	if got := ValueOf(id); got != 220 {
		t.Fatalf("root value changed after duplicate: %d", got)
	}
	if EntryCount() != before {
		t.Fatalf("duplicate left a partial entry")
	}
}

func TestInvalidWritesLeaveNoPartialIndex(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := EntryCount()
	mustPanic(t, "future observation", func() { Post(cross(cur), 1234567891, 214, digest("a")) })
	mustPanic(t, "short digest", func() { Post(cross(cur), 1234566000, 214, "abc") })
	mustPanic(t, "uppercase digest", func() { Post(cross(cur), 1234566000, 214, digest("A")) })
	mustPanic(t, "negative cm", func() { Post(cross(cur), 1234566000, -1, digest("a")) })
	mustPanic(t, "mm-as-cm slip", func() { Post(cross(cur), 1234566000, 2140, digest("a")) })
	mustPanic(t, "zero time", func() { Post(cross(cur), 0, 214, digest("a")) })
	if got := RootAt(1234566000); got != 0 {
		t.Fatalf("invalid writes left an index entry: RootAt=%d", got)
	}
	if EntryCount() != before {
		t.Fatalf("invalid writes changed entry count")
	}
}

func TestAnnotateNeverChangesRoot(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	root := Post(cross(cur), 1234565100, 214, digest("d"))
	testing.SetRealm(testing.NewUserRealm(bob))
	corroboration := Annotate(cross(cur), root, 214, digest("e"))
	correction := Annotate(cross(cur), root, 150, digest("f"))
	if ValueOf(root) != 214 || ObservedAt(root) != 1234565100 {
		t.Fatalf("root changed after annotations")
	}
	if RootOf(corroboration) != root || RootOf(correction) != root {
		t.Fatalf("annotations do not point at root")
	}
	if CallerOf(correction) != bob.String() {
		t.Fatalf("annotation caller not recorded")
	}
	mustPanic(t, "annotate an annotation", func() { Annotate(cross(cur), correction, 150, digest("a")) })
	mustPanic(t, "annotate missing root", func() { Annotate(cross(cur), 999999, 150, digest("a")) })
	mustPanic(t, "annotate bad digest", func() { Annotate(cross(cur), root, 214, "nope") })
	if ValueOf(root) != 214 {
		t.Fatalf("root changed after failed annotations")
	}
}

func TestMissingExactTimeDespiteAdjacent(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	Post(cross(cur), 1234501200-900, 210, digest("a"))
	Post(cross(cur), 1234501200+900, 218, digest("a"))
	if got := RootAt(1234501200); got != 0 {
		t.Fatalf("RootAt substituted an adjacent sample: %d", got)
	}
}

func TestPaginationBeyondTen(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	base := int64(1234550000)
	var firstRoot int64
	for i := int64(0); i < 12; i++ {
		id := Post(cross(cur), base+i*900, 200+i, digest("a"))
		if i == 0 {
			firstRoot = id
		}
	}
	home := Render("")
	latest := fmtTime(base + 11*900)
	oldest := fmtTime(base)
	if !strings.Contains(home, latest) {
		t.Fatalf("home missing latest reading %s", latest)
	}
	if strings.Contains(home, oldest) {
		t.Fatalf("home shows more than %d readings (oldest %s present)", pageSize, oldest)
	}
	if n := strings.Count(home, "(root #"); n != pageSize {
		t.Fatalf("home shows %d roots, want %d", n, pageSize)
	}

	// 12 annotations on the first root: page 1 bounded, cursor to page 2.
	var lastAnn int64
	for i := int64(0); i < 12; i++ {
		lastAnn = Annotate(cross(cur), firstRoot, 200, digest("b"))
	}
	page1 := Render("obs/" + strconv.FormatInt(firstRoot, 10))
	if n := strings.Count(page1, "Claim #"); n != pageSize {
		t.Fatalf("obs page 1 shows %d claims, want %d", n, pageSize)
	}
	if !strings.Contains(page1, "More claims") {
		t.Fatalf("obs page 1 missing continuation cursor")
	}
	// Cursor is the 10th annotation id; annotations were issued in order.
	cursor := lastAnn - 2
	page2 := Render("obs/" + strconv.FormatInt(firstRoot, 10) + "/" + strconv.FormatInt(cursor, 10))
	if n := strings.Count(page2, "Claim #"); n != 2 {
		t.Fatalf("obs page 2 shows %d claims, want 2", n)
	}
	if strings.Contains(page2, "More claims") {
		t.Fatalf("obs page 2 should be the last page")
	}
	t.Log("home render:\n" + home)
	t.Log("obs page 1 render:\n" + page1)
}
