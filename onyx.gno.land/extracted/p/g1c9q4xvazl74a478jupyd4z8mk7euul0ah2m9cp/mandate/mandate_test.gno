package mandate

import "testing"

var (
	alice = address("g1c9q4xvazl74a478jupyd4z8mk7euul0ah2m9cp")
	bob   = address("g1wdjkuer9wgc47h6lta047h6lta047h6l56jtjc")
)

// evilAuthority is a foreign impl of Authority. Class 3.
type evilAuthority struct{}

func (evilAuthority) Kind() string     { return "member" }
func (evilAuthority) Subject() address { return alice }

// wrappedAuthority embeds a canonical authority. Sealing by marker
// method would let this through; the concrete-type switch must not.
type wrappedAuthority struct {
	Authority
}

func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	defer func() {
		if recover() == nil {
			t.Fatalf("%s: expected panic", name)
		}
	}()
	fn()
}

func TestCanonicalAuthority(t *testing.T) {
	if !IsCanonicalAuthority(NewMemberAuthority(alice)) {
		t.Fatalf("member authority must be canonical")
	}
	if !IsCanonicalAuthority(NewContractAuthority(alice, "gno.land/r/demo/app")) {
		t.Fatalf("contract authority must be canonical")
	}
	if IsCanonicalAuthority(evilAuthority{}) {
		t.Fatalf("foreign authority impl must be rejected")
	}
	if IsCanonicalAuthority(wrappedAuthority{NewMemberAuthority(alice)}) {
		t.Fatalf("embedding wrapper must be rejected")
	}
	mustPanic(t, "evil authority", func() { RequireCanonicalAuthority(evilAuthority{}) })
}

func TestLeaseConsumeAndLimits(t *testing.T) {
	lease := NewLease(NewMandate(alice, "gno.land/r/demo/app", 2, 2000))
	if got := lease.Consume(alice, "gno.land/r/demo/app", 1000); got != 1 {
		t.Fatalf("remaining after 1 call: want 1, got %d", got)
	}
	mustPanic(t, "wrong agent", func() { lease.Consume(bob, "gno.land/r/demo/app", 1000) })
	mustPanic(t, "wrong target", func() { lease.Consume(alice, "gno.land/r/demo/other", 1000) })
	if lease.Used() != 1 {
		t.Fatalf("refused calls must not mutate: used=%d", lease.Used())
	}
	lease.Consume(alice, "gno.land/r/demo/app", 1000)
	if lease.StatusAt(1000) != "EXHAUSTED" {
		t.Fatalf("want EXHAUSTED, got %s", lease.StatusAt(1000))
	}
	mustPanic(t, "over budget", func() { lease.Consume(alice, "gno.land/r/demo/app", 1000) })
}

func TestLeaseExpiryAndRevoke(t *testing.T) {
	lease := NewLease(NewMandate(alice, "gno.land/r/demo/app", 5, 2000))
	if lease.StatusAt(2000) != "EXPIRED" {
		t.Fatalf("want EXPIRED at expiry, got %s", lease.StatusAt(2000))
	}
	mustPanic(t, "expired consume", func() { lease.Consume(alice, "gno.land/r/demo/app", 2001) })
	lease.Revoke()
	if lease.StatusAt(1000) != "REVOKED" {
		t.Fatalf("want REVOKED, got %s", lease.StatusAt(1000))
	}
	mustPanic(t, "revoked consume", func() { lease.Consume(alice, "gno.land/r/demo/app", 1000) })
}

func TestMandateValidation(t *testing.T) {
	mustPanic(t, "zero calls", func() { NewMandate(alice, "gno.land/r/demo/app", 0, 2000) })
	mustPanic(t, "pure target", func() { NewMandate(alice, "gno.land/p/demo/lib", 1, 2000) })
	mustPanic(t, "no expiry", func() { NewMandate(alice, "gno.land/r/demo/app", 1, 0) })
}

func TestHash(t *testing.T) {
	h := HashText("ironseal")
	if !IsHash(h) {
		t.Fatalf("hash not recognised: %s", h)
	}
	if IsHash("xyz") || IsHash(h+"00") {
		t.Fatalf("bad hash accepted")
	}
	if HashText("ironseal") != h || HashText("other") == h {
		t.Fatalf("hash must be deterministic and input-sensitive")
	}
}
