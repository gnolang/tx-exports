package owned

import (
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nym-deleo123/reclaim/terms"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	mod   = testutils.TestAddress("moderator")
	sweep = testutils.TestAddress("sweeper")
)

func expiring() terms.Terms {
	t := terms.Fair()
	t.Expiry = terms.ExpiryFixed
	t.DefaultTTL = time.Hour
	t.GracePeriod = time.Hour
	t.SweepAllowed = true
	return t
}

func evicting() terms.Terms {
	t := terms.Fair()
	t.ModerationMode = terms.ModerationEvict
	t.EvictionWindow = time.Hour
	return t
}

// mustPanic asserts fn panics with exactly msg.
func mustPanic(t *testing.T, msg string, fn func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q, got none", msg)
		}
		got := ""
		switch x := r.(type) {
		case string:
			got = x
		case error:
			got = x.Error()
		}
		if got != msg {
			t.Fatalf("expected panic %q, got %q", msg, got)
		}
	}()
	fn()
}

// secondsToHeights converts a duration to SkipHeights units (5 s per height).
func skip(d time.Duration) { testing.SkipHeights(int64(d/time.Second)/5 + 1) }

func TestPutAndOwnership(t *testing.T) {
	s := New(terms.Fair())
	id := s.Put(alice, "", "hello")
	r, ok := s.Get(id)
	uassert.True(t, ok)
	uassert.Equal(t, alice, r.Owner)
	uassert.Equal(t, 1, s.CountOwnedBy(alice))
	uassert.True(t, s.EstimatedBytes(alice) > 0)
	uassert.Equal(t, s.EstimatedBytes(alice), s.LiveBytes())
}

// Invariant 1: only the owner can free a record's bytes.
func TestOnlyOwnerReleases(t *testing.T) {
	s := New(terms.Fair())
	id := s.Put(alice, "", "hello")
	for _, who := range []address{bob, mod, sweep} {
		mustPanic(t, ErrNotOwner, func() { s.Release(who, id) })
	}
	uassert.Equal(t, 1, s.Size())
	s.Release(alice, id)
	uassert.Equal(t, 0, s.Size())
	uassert.Equal(t, int64(0), s.LiveBytes())
	uassert.Equal(t, 0, s.Owners())
}

func TestOnlyOwnerUpdates(t *testing.T) {
	s := New(terms.Fair())
	id := s.Put(alice, "", "a")
	mustPanic(t, ErrNotOwner, func() { s.Update(bob, id, "b") })
	s.Update(alice, id, "a much longer value than before")
	r, _ := s.Get(id)
	uassert.Equal(t, "a much longer value than before", r.Value.(string))
	uassert.Equal(t, s.EstimatedBytes(alice), r.EstBytes)
}

// Invariant 2: hidden/evicted records never free bytes.
func TestHideKeepsBytes(t *testing.T) {
	s := New(terms.Fair())
	id := s.Put(alice, "", "spam?")
	before := s.LiveBytes()
	s.Hide(mod, id, "spam")
	uassert.True(t, s.IsHidden(id))
	uassert.Equal(t, before, s.LiveBytes())
	uassert.Equal(t, 1, s.Size())
	// owner can still release a hidden record
	s.Release(alice, id)
	uassert.Equal(t, 0, s.Size())
}

func TestHideNeedsModerationTerms(t *testing.T) {
	x := terms.Fair()
	x.ModerationMode = terms.ModerationNone
	s := New(x)
	id := s.Put(alice, "", "x")
	mustPanic(t, ErrNoModeration, func() { s.Hide(mod, id, "") })
}

func TestEvictWindowThenNotSweepable(t *testing.T) {
	s := New(evicting()) // SweepAllowed = false: evicted stays hidden forever
	id := s.Put(alice, "", "x")
	s.Evict(mod, id, "off-topic")
	skip(2 * time.Hour)
	uassert.Equal(t, 0, s.Sweep(sweep, 10))
	uassert.Equal(t, 1, s.Size())
	s.Release(alice, id)
	uassert.Equal(t, 0, s.Size())
}

func TestEvictThenSweepableAfterWindow(t *testing.T) {
	x := evicting()
	x.SweepAllowed = true
	s := New(x)
	id := s.Put(alice, "", "x")
	s.Evict(mod, id, "off-topic")
	uassert.Equal(t, 0, s.Sweep(sweep, 10)) // inside the owner's window
	skip(2 * time.Hour)
	uassert.Equal(t, 1, s.Sweep(sweep, 10))
	uassert.Equal(t, 0, s.Size())
}

func TestEvictNeedsEvictTerms(t *testing.T) {
	s := New(terms.Fair())
	id := s.Put(alice, "", "x")
	mustPanic(t, ErrNoEviction, func() { s.Evict(mod, id, "") })
}

// Invariant 3: sweep only after expiry + grace, and only if terms allow.
func TestSweepTiming(t *testing.T) {
	s := New(expiring())
	id := s.Put(alice, "", "temp")
	uassert.Equal(t, 0, s.Sweep(sweep, 10))
	skip(time.Hour) // expired, but inside grace
	uassert.Equal(t, 0, s.Sweep(sweep, 10))
	uassert.Equal(t, 1, s.Size())
	skip(time.Hour) // past grace
	uassert.Equal(t, 1, s.Sweep(sweep, 10))
	_, ok := s.Get(id)
	uassert.False(t, ok)
}

func TestSweepNotAllowed(t *testing.T) {
	x := expiring()
	x.SweepAllowed = false
	s := New(x)
	s.Put(alice, "", "temp")
	skip(10 * time.Hour)
	uassert.Equal(t, 0, s.Sweep(sweep, 10))
	uassert.Equal(t, 1, s.Size())
}

func TestOwnerExpiry(t *testing.T) {
	x := terms.Fair()
	x.Expiry = terms.ExpiryOwnerSet
	s := New(x)
	id := s.Put(alice, "", "x")
	mustPanic(t, ErrNotOwner, func() { s.SetExpiry(bob, id, time.Now().Add(time.Hour)) })
	mustPanic(t, ErrPastExpiry, func() { s.SetExpiry(alice, id, time.Now()) })
	s.SetExpiry(alice, id, time.Now().Add(time.Hour))
	r, _ := s.Get(id)
	uassert.False(t, r.ExpiresAt().IsZero())
}

// Invariant 4: terms versions are immutable per record.
func TestTermsVersionImmutable(t *testing.T) {
	s := New(terms.Fair())
	old := s.Put(alice, "", "v1")

	v2 := expiring()
	v2.Version = 2
	s.SetTerms(v2)
	mustPanic(t, ErrTermsVersion, func() { s.SetTerms(v2) })

	young := s.Put(bob, "", "v2")
	skip(3 * time.Hour)
	// only the v2 record is sweepable; the v1 record keeps v1's no-sweep promise
	uassert.Equal(t, 1, s.Sweep(sweep, 10))
	_, ok := s.Get(old)
	uassert.True(t, ok)
	_, ok = s.Get(young)
	uassert.False(t, ok)
	r, _ := s.Get(old)
	uassert.Equal(t, 1, r.TermsVersion)
}

func TestRejectsUnfairTerms(t *testing.T) {
	x := terms.Fair()
	x.AdminCanDelete = true
	mustPanic(t, ErrAdminDelete, func() { New(x) })
	x = terms.Fair()
	x.OwnerCanRelease = false
	mustPanic(t, ErrOwnerRelease, func() { New(x) })
}

func TestReleaseNBounded(t *testing.T) {
	s := New(terms.Fair())
	for i := 0; i < 7; i++ {
		s.Put(alice, "", "x")
	}
	s.Put(bob, "", "keep")
	n, bytes := s.ReleaseN(alice, 5)
	uassert.Equal(t, 5, n)
	uassert.True(t, bytes > 0)
	uassert.Equal(t, 2, s.CountOwnedBy(alice))
	uassert.Equal(t, 2, s.ReleaseAll(alice))
	uassert.Equal(t, 0, s.CountOwnedBy(alice))
	uassert.Equal(t, 1, s.CountOwnedBy(bob))
	mustPanic(t, ErrBadMax, func() { s.ReleaseN(alice, 0) })
	mustPanic(t, ErrBadMax, func() { s.ReleaseN(alice, DefaultMaxBatch+1) })
}

func TestOwnedByPaging(t *testing.T) {
	s := New(terms.Fair())
	for i := 0; i < 5; i++ {
		s.Put(alice, "", "x")
	}
	uassert.Equal(t, 2, len(s.OwnedBy(alice, 0, 2)))
	uassert.Equal(t, 2, len(s.OwnedBy(alice, 1, 2)))
	uassert.Equal(t, 1, len(s.OwnedBy(alice, 2, 2)))
	uassert.Equal(t, 0, len(s.OwnedBy(bob, 0, 2)))
}

func TestIterateSkipsHidden(t *testing.T) {
	s := New(terms.Fair())
	a := s.Put(alice, "", "a")
	s.Put(bob, "", "b")
	s.Hide(mod, a, "")
	n := 0
	s.Iterate(0, 10, false, func(r Record) bool { n++; return false })
	uassert.Equal(t, 1, n)
	n = 0
	s.Iterate(0, 10, true, func(r Record) bool { n++; return false })
	uassert.Equal(t, 2, n)
}

// Property-style check: random interleavings never let a non-owner free bytes
// and keep the byte accounting consistent.
func TestRandomizedInvariants(t *testing.T) {
	s := New(terms.Fair())
	actors := []address{alice, bob, mod}
	var ids []string
	seed := uint64(42)
	next := func(n int) int {
		seed = seed*6364136223846793005 + 1442695040888963407
		return int((seed >> 33) % uint64(n))
	}
	for step := 0; step < 300; step++ {
		who := actors[next(len(actors))]
		switch next(4) {
		case 0, 1:
			ids = append(ids, s.Put(who, "", "v"))
		case 2:
			if len(ids) == 0 {
				continue
			}
			id := ids[next(len(ids))]
			r, ok := s.Get(id)
			if !ok {
				continue
			}
			if r.Owner == who {
				s.Release(who, id)
			} else {
				mustPanic(t, ErrNotOwner, func() { s.Release(who, id) })
			}
		case 3:
			if len(ids) == 0 {
				continue
			}
			id := ids[next(len(ids))]
			if _, ok := s.Get(id); ok {
				before := s.Size()
				s.Hide(who, id, "")
				uassert.Equal(t, before, s.Size())
			}
		}
		var sum int64
		for _, a := range actors {
			sum += s.EstimatedBytes(a)
		}
		uassert.Equal(t, s.LiveBytes(), sum)
	}
}
