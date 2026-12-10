package whyfail

import "testing"

func TestFormat(t *testing.T) {
	got := Format("gno.land/r/alice/vault", "Withdraw", "not_owner", "only the owner may withdraw")
	want := "gno.land/r/alice/vault: Withdraw: not_owner: only the owner may withdraw"
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
}

func TestFormatFlattensNewlines(t *testing.T) {
	got := Format("gno.land/r/a/b", "F", "c", "line1\nline2")
	if got != "gno.land/r/a/b: F: c: line1 line2" {
		t.Fatalf("got %q", got)
	}
}

func TestParseRoundTrip(t *testing.T) {
	msg := Format("gno.land/r/alice/vault", "Withdraw", "amount_too_large", "asked 10: has 5")
	p, ok := Parse(msg)
	if !ok {
		t.Fatal("not parsed")
	}
	if p.Realm != "gno.land/r/alice/vault" || p.Func != "Withdraw" || p.Code != "amount_too_large" || p.Detail != "asked 10: has 5" {
		t.Fatalf("bad parse: %+v", p)
	}
}

func TestParseRejects(t *testing.T) {
	for _, s := range []string{
		"plain panic",
		"gno.land/p/alice/lib: F: code: detail", // not a realm
		"gno.land/r/a/b: 1F: code: detail",      // bad function name
		"gno.land/r/a/b: F: Bad-Code: detail",   // bad code
		"gno.land/r/a/b: F: code",               // missing detail
	} {
		if _, ok := Parse(s); ok {
			t.Errorf("Parse(%q) accepted", s)
		}
	}
}

func TestIsCode(t *testing.T) {
	good := []string{"not_owner", "a", "x1", "too_many_2"}
	bad := []string{"", "Not", "1x", "a-b", "a b", "_a"}
	for _, s := range good {
		if !IsCode(s) {
			t.Errorf("IsCode(%q) = false", s)
		}
	}
	for _, s := range bad {
		if IsCode(s) {
			t.Errorf("IsCode(%q) = true", s)
		}
	}
}

func TestFormatPanicsOnBadCode(t *testing.T) {
	defer func() {
		r := recover()
		if r == nil {
			t.Fatal("expected a panic")
		}
		if r.(string) != `whyfail: invalid code "Not Snake": use lower snake_case, like not_owner` {
			t.Fatalf("unexpected panic %v", r)
		}
	}()
	Format("gno.land/r/a/b", "F", "Not Snake", "x")
}

func TestAssertTrueDoesNothing(t *testing.T) {
	Assert(true, "F", "code", "never")
}
