package relay

import (
	"chain"
	"strings"
	"testing"
)

const succ = "gno.land/r/test/app/v2"

// abortMsg runs fn and returns its panic message, or "" if it did not panic.
// Pure packages panic locally (no realm boundary), so recover() is used here
// rather than revive().
func abortMsg(fn func()) (msg string) {
	defer func() {
		r := recover()
		if r == nil {
			return
		}
		switch v := r.(type) {
		case string:
			msg = v
		case error:
			msg = v.Error()
		default:
			msg = "non-string panic"
		}
	}()
	fn()
	return ""
}

func expectAbort(t *testing.T, want string, fn func()) {
	t.Helper()
	got := abortMsg(fn)
	if got != want {
		t.Errorf("want panic %q, got %q", want, got)
	}
}

func TestLifecycle(t *testing.T) {
	admin := chain.PackageAddress("test/admin")
	bob := chain.PackageAddress("test/bob")
	l := New(admin)

	if l.IsDeprecated() || l.Banner() != "" {
		t.Fatalf("new lifecycle should be active with no banner")
	}
	l.AssertActive() // must not panic

	expectAbort(t, "relay: only the admin can deprecate", func() { l.Deprecate(bob, succ, "") })
	expectAbort(t, "relay: successor must be a realm path like gno.land/r/...", func() {
		l.Deprecate(admin, "gno.land/p/test/lib", "")
	})

	l.Deprecate(admin, succ, "v1 had a rounding bug")

	if !l.IsDeprecated() || l.Successor() != succ || l.Note() != "v1 had a rounding bug" {
		t.Fatalf("deprecation not recorded")
	}
	expectAbort(t, "relay: this version is deprecated, use "+succ, func() { l.AssertActive() })
	expectAbort(t, "relay: already deprecated", func() { l.Deprecate(admin, succ, "") })

	if !l.IsSuccessor(succ) || l.IsSuccessor("gno.land/r/evil/app") {
		t.Errorf("IsSuccessor wrong")
	}
	l.AssertSuccessor(succ) // must not panic
	expectAbort(t, "relay: caller gno.land/r/evil/app is not the successor", func() {
		l.AssertSuccessor("gno.land/r/evil/app")
	})

	b := l.Banner()
	if !strings.Contains(b, "deprecated") || !strings.Contains(b, "(/r/test/app/v2)") || !strings.Contains(b, "rounding bug") {
		t.Errorf("banner missing content:\n%s", b)
	}
}

func TestHelpers(t *testing.T) {
	if WebLink("gno.land/r/a/b") != "/r/a/b" {
		t.Errorf("WebLink wrong: %s", WebLink("gno.land/r/a/b"))
	}
	AssertPredecessor("gno.land/r/a/v1", "gno.land/r/a/v1") // must not panic
	expectAbort(t, "relay: caller gno.land/r/x is not the trusted predecessor", func() {
		AssertPredecessor("gno.land/r/x", "gno.land/r/a/v1")
	})
}
