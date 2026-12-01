package peta

import (
	"strings"
	"testing"
)

func asCode(cur realm, fn func(_ int, rlm realm)) {
	func(cur realm) { fn(0, cur) }(cross(cur))
}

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

const self = "gno.land/p/g1wqe0anscddfqgeqxdcgru6an0awzer8stq3c7e/gembok/peta"

func TestOwnerCanMutateMap(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		m := New(0, rlm)
		if m.Set(0, rlm, "b", 2) {
			t.Fatal("Set on a new key reported updated")
		}
		m.Set(0, rlm, "a", "satu")
		if !m.Set(0, rlm, "b", 3) {
			t.Fatal("Set on an existing key did not report updated")
		}
		if v, ok := m.Get("b"); !ok || v != 3 {
			t.Fatalf("Get(b) = %v, %v", v, ok)
		}
		if _, ok := m.Get("zzz"); ok {
			t.Fatal("Get on a missing key reported ok")
		}
		if got := strings.Join(m.Keys(0, 10), ","); got != "a,b" {
			t.Fatalf("Keys = %q", got)
		}
		if got := strings.Join(m.Keys(1, 10), ","); got != "b" {
			t.Fatalf("Keys(1) = %q", got)
		}
		if v, removed := m.Remove(0, rlm, "a"); !removed || v != "satu" {
			t.Fatalf("Remove(a) = %v, %v", v, removed)
		}
		if m.Size() != 1 || m.Has("a") || m.Owner() != self {
			t.Fatalf("after Remove: size=%d has(a)=%v owner=%q", m.Size(), m.Has("a"), m.Owner())
		}
	})
}

func TestMapRefuses(cur realm, t *testing.T) {
	asCode(cur, func(_ int, rlm realm) {
		m := New(0, rlm)
		forged := testing.MakeRealm(rlm.Address(), self, testing.OriginRealm())
		mustPanic(t, "peta.Map.Set: realm value is not the live caller's cur", func() { m.Set(0, forged, "k", "v") })
		mustPanic(t, "peta.Map.Remove: nil realm", func() { m.Remove(0, nil, "k") })
		var zero Map
		mustPanic(t, "has no owner", func() { zero.Set(0, rlm, "k", "v") })
	})
}
