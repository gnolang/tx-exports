package gembok

import (
	"strings"
	"testing"
)

// In a /p/ test, `cur` is the user (EOA) realm. Crossing into a closure
// declared here promotes it to a live code-realm cur whose PkgPath is this
// package (the same trick grc20's tests use), so this package plays the
// owner realm in the tests below.
func asCode(cur realm, fn func(_ int, rlm realm)) {
	func(cur realm) { fn(0, cur) }(cross(cur))
}

// mustPanic fails unless fn panics with a message containing want.
func mustPanic(t *testing.T, want string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected a panic containing %q, got none", want)
		}
		s, _ := r.(string)
		if !strings.Contains(s, want) {
			t.Fatalf("expected a panic containing %q, got %v", want, r)
		}
	}()
	fn()
}

const self = "gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok"

func TestOwnerCanMutateCounter(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		if c.Owner() != self {
			t.Fatalf("owner = %q, want %q", c.Owner(), self)
		}
		c.Inc(0, rlm)
		c.Add(0, rlm, 5)
		c.Add(0, rlm, -2)
		if c.Get() != 4 {
			t.Fatalf("Get() = %d, want 4", c.Get())
		}
	})
}

func TestSubIdentityCountsAsOwner(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		c.Inc(0, rlm.Sub("vault"))
		fromSub := NewCounter(0, rlm.Sub("vault"))
		if fromSub.Owner() != self {
			t.Fatalf("owner of a sub-created counter = %q, want host %q", fromSub.Owner(), self)
		}
		fromSub.Inc(0, rlm)
		if c.Get() != 1 || fromSub.Get() != 1 {
			t.Fatal("sub identity was not accepted")
		}
	})
}

func TestRefusesNilRealm(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		mustPanic(t, "nil realm", func() { c.Inc(0, nil) })
		mustPanic(t, "nil realm", func() { NewLock(0, nil) })
	})
}

func TestRefusesUserRealm(cur realm, t *testing.T) {
	// The test's own cur is a live user realm: it may not own anything.
	mustPanic(t, "only a code realm", func() { NewCounter(0, cur) })
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		mustPanic(t, "gembok: Counter.Inc", func() { c.Inc(0, rlm.Previous()) })
	})
}

func TestRefusesForgedRealm(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		// Same pkgpath and address as the owner, but not a live frame's cur.
		forged := testing.MakeRealm(rlm.Address(), self, testing.OriginRealm())
		mustPanic(t, "not the live caller's cur", func() { c.Inc(0, forged) })
		mustPanic(t, "not the live caller's cur", func() { NewCounter(0, forged) })
	})
}

func TestRefusesStaleRealm(cur realm, t *testing.T) {
	// A cur that outlived its frame (e.g. returned by a careless function).
	stale := func(cur realm) realm { return cur }(cross(cur))
	asCode(cur, func(_ int, rlm realm) {
		c := NewCounter(0, rlm)
		mustPanic(t, "not the live caller's cur", func() { c.Inc(0, stale) })
	})
}

func TestZeroValuesRefuseEverything(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		var c Counter
		var l Lock
		mustPanic(t, "has no owner", func() { c.Inc(0, rlm) })
		mustPanic(t, "has no owner", func() { l.Check(0, rlm, "test") })
	})
}

// twin has Counter's exact layout.
type twin struct {
	lock Lock
	n    int
}

func TestNoTypePunThroughAny(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		var x any = NewCounter(0, rlm)
		if _, ok := x.(*twin); ok {
			t.Fatal("*Counter asserted to a look-alike type")
		}
	})
}

// guarded shows Lock as a building block for your own /p/ types.
type guarded struct {
	lock Lock
	note string
}

func (g *guarded) SetNote(_ int, rlm realm, s string) {
	g.lock.Check(0, rlm, "guarded.SetNote")
	g.note = s
}

func TestLockAsBuildingBlock(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		g := &guarded{lock: NewLock(0, rlm)}
		g.SetNote(0, rlm, "ok")
		if g.note != "ok" || g.lock.Owner() != self {
			t.Fatalf("note=%q owner=%q", g.note, g.lock.Owner())
		}
		mustPanic(t, "nil realm", func() { g.SetNote(0, nil, "x") })
	})
}
