package riverwatch

import (
	"strconv"
	"strings"
	"testing"

	almanac "gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac"
)

// Test clock starts at 1234567890 in every test; realm state (both
// realms) persists across tests in a package run, so each test watches a
// distinct exact time and captures returned ids.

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

const now0 = 1234567890

func TestLifecycleMetAndReceiptImmutable(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	watchT := int64(now0 + 900)
	id := Open(cross(cur), watchT, 200)

	// Too early: no exact-time reading exists; stays pending.
	mustPanic(t, "resolve before reading", func() { Resolve(cross(cur), id) })
	if IsResolved(id) || PinnedRoot(id) != 0 {
		t.Fatalf("watch resolved without evidence")
	}

	testing.SkipHeights(200)                    // +1000s: watch time is now in the past
	testing.SetRealm(testing.NewUserRealm(bob)) // keeper is a different caller than opener
	root := almanac.Post(cross(cur), watchT, 214, digest("a"))

	testing.SetRealm(testing.NewUserRealm(alice))
	if met := Resolve(cross(cur), id); !met {
		t.Fatalf("214 >= 200 must be met")
	}
	rRoot, rObs, rCM, rThr, rMet := ReceiptOf(id)
	if rRoot != root || rObs != watchT || rCM != 214 || rThr != 200 || !rMet {
		t.Fatalf("receipt = (%d,%d,%d,%d,%v), want (%d,%d,214,200,true)",
			rRoot, rObs, rCM, rThr, rMet, root, watchT)
	}

	// Repeat resolve: same answer, receipt untouched.
	if met := Resolve(cross(cur), id); !met {
		t.Fatalf("repeat resolve changed result")
	}

	// A later conflicting claim cannot rewrite the decision.
	testing.SetRealm(testing.NewUserRealm(bob))
	almanac.Annotate(cross(cur), root, 150, digest("b"))
	rRoot2, _, rCM2, _, rMet2 := ReceiptOf(id)
	if rRoot2 != root || rCM2 != 214 || !rMet2 {
		t.Fatalf("receipt changed after annotation: (%d,%d,%v)", rRoot2, rCM2, rMet2)
	}
	if almanac.ValueOf(root) != 214 {
		t.Fatalf("root changed after annotation")
	}

	page := Render("watch/" + strconv.FormatInt(id, 10))
	if !strings.Contains(page, "threshold met") || !strings.Contains(page, "214 cm") {
		t.Fatalf("watch page does not show the decision:\n%s", page)
	}
	t.Log("resolved watch render:\n" + page)
}

func TestThresholdEquality(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	watchT := int64(now0 + 1900)
	id := Open(cross(cur), watchT, 214)
	testing.SkipHeights(400) // +2000s
	almanac.Post(cross(cur), watchT, 214, digest("c"))
	if met := Resolve(cross(cur), id); !met {
		t.Fatalf("cm == threshold must count as met (>=)")
	}
}

func TestBelowThreshold(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	watchT := int64(now0 + 2900)
	id := Open(cross(cur), watchT, 300)
	testing.SkipHeights(600) // +3000s
	almanac.Post(cross(cur), watchT, 214, digest("d"))
	if met := Resolve(cross(cur), id); met {
		t.Fatalf("214 >= 300 must not be met")
	}
	page := Render("watch/" + strconv.FormatInt(id, 10))
	if !strings.Contains(page, "threshold not met") {
		t.Fatalf("watch page missing not-met result:\n%s", page)
	}
}

func TestNoBackdating(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "open in past", func() { Open(cross(cur), now0-900, 200) })
	mustPanic(t, "open at now", func() { Open(cross(cur), now0, 200) })
	mustPanic(t, "open too far ahead", func() { Open(cross(cur), now0+31*24*60*60, 200) })
	mustPanic(t, "threshold out of range", func() { Open(cross(cur), now0+900, 2001) })
	mustPanic(t, "resolve missing watch", func() { Resolve(cross(cur), 999999) })
}

func TestMissingExactTimeStaysPending(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	watchT := int64(now0 + 3900)
	id := Open(cross(cur), watchT, 200)
	testing.SkipHeights(1000) // +5000s
	// Adjacent samples exist; the exact one does not.
	almanac.Post(cross(cur), watchT-900, 500, digest("e"))
	almanac.Post(cross(cur), watchT+900, 500, digest("e"))
	mustPanic(t, "resolve with only adjacent samples", func() { Resolve(cross(cur), id) })
	if IsResolved(id) {
		t.Fatalf("watch resolved from an adjacent sample")
	}
	// Exact sample arrives (below threshold): now it resolves, honestly.
	almanac.Post(cross(cur), watchT, 180, digest("f"))
	if met := Resolve(cross(cur), id); met {
		t.Fatalf("180 >= 200 must not be met")
	}
	_, _, cm, _, _ := ReceiptOf(id)
	if cm != 180 {
		t.Fatalf("receipt cm = %d, want exact-time 180", cm)
	}
}

func TestWatchHomeBounded(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	var last int64
	for i := int64(0); i < 12; i++ {
		last = Open(cross(cur), now0+10000+i*900, 200)
	}
	home := Render("")
	if n := strings.Count(home, "Watch #"); n != pageSize {
		t.Fatalf("home shows %d watches, want %d\n%s", n, pageSize, home)
	}
	if !strings.Contains(home, "Watch #"+strconv.FormatInt(last, 10)) {
		t.Fatalf("home missing latest watch")
	}
	t.Log("watch home render:\n" + home)
}
