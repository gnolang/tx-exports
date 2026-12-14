package receiptledger

import (
	"strings"
	"testing"
)

var (
	alice = address("alice___________________")
	bob   = address("bob_____________________")
	carol = address("carol___________________")
)

const (
	hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	hashB = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	hashC = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
)

func reset() {
	receipts = make(map[string]*receipt)
	order = nil
}

// mustPanic asserts fn aborts. Crossing-function panics cross a realm
// boundary, so they are caught with revive rather than recover.
func mustPanic(t *testing.T, name string, fn func()) {
	t.Helper()
	if revive(fn) == nil {
		t.Fatalf("%s: expected panic, got none", name)
	}
}

func TestAnchorAndVerify(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Anchor(cross(cur), hashA, "Sample token review", "SAMPLE", 42, "https://example.com/report")
	if got != hashA {
		t.Fatalf("Anchor returned %q, want %q", got, hashA)
	}
	if !Verify(hashA) || !Exists(hashA) || Count() != 1 {
		t.Fatalf("Verify/Exists/Count wrong after anchor")
	}
	if Verify(hashB) || Exists(hashB) {
		t.Fatalf("unknown hash must not verify or exist")
	}
	found, title, subject, uri, risk, registrant, _, revoked, endorsements := Get(hashA)
	if !found || title != "Sample token review" || subject != "SAMPLE" ||
		uri != "https://example.com/report" || risk != 42 ||
		registrant != alice.String() || revoked || endorsements != 0 {
		t.Fatalf("Get returned unexpected fields")
	}
	if HashAt(0) != hashA {
		t.Fatalf("HashAt(0) wrong")
	}
}

func TestAnchorNormalisesUppercaseHash(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	got := Anchor(cross(cur), strings.ToUpper(hashB), "Upper", "UP", 10, "")
	if got != hashB || !Verify(strings.ToUpper(hashB)) {
		t.Fatalf("uppercase hash not normalised")
	}
}

func TestDuplicateAnchorPanics(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Anchor(cross(cur), hashA, "First", "ONE", 10, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "duplicate anchor by another address", func() {
		Anchor(cross(cur), hashA, "Second", "TWO", 20, "")
	})
	if Count() != 1 {
		t.Fatalf("duplicate anchor changed state")
	}
}

func TestAnchorValidation(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	cases := []struct {
		name string
		fn   func()
	}{
		{"short hash", func() { Anchor(cross(cur), "abc", "T", "S", 1, "") }},
		{"non-hex hash", func() { Anchor(cross(cur), strings.Repeat("g", 64), "T", "S", 1, "") }},
		{"zero hash", func() { Anchor(cross(cur), strings.Repeat("0", 64), "T", "S", 1, "") }},
		{"empty title", func() { Anchor(cross(cur), hashA, "  ", "S", 1, "") }},
		{"long title", func() { Anchor(cross(cur), hashA, strings.Repeat("x", 121), "S", 1, "") }},
		{"empty subject", func() { Anchor(cross(cur), hashA, "T", "", 1, "") }},
		{"risk too high", func() { Anchor(cross(cur), hashA, "T", "S", 101, "") }},
		{"risk negative", func() { Anchor(cross(cur), hashA, "T", "S", -1, "") }},
		{"bad uri scheme", func() { Anchor(cross(cur), hashA, "T", "S", 1, "javascript:alert(1)") }},
		{"uri with space", func() { Anchor(cross(cur), hashA, "T", "S", 1, "https://example.com/a b") }},
	}
	for _, c := range cases {
		mustPanic(t, c.name, c.fn)
	}
	if Count() != 0 {
		t.Fatalf("invalid anchors changed state")
	}
}

func TestEndorseRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Anchor(cross(cur), hashA, "Report", "SUBJ", 30, "")
	mustPanic(t, "self endorse", func() { Endorse(cross(cur), hashA) })
	testing.SetRealm(testing.NewUserRealm(bob))
	if n := Endorse(cross(cur), hashA); n != 1 {
		t.Fatalf("first endorsement = %d, want 1", n)
	}
	mustPanic(t, "double endorse", func() { Endorse(cross(cur), hashA) })
	testing.SetRealm(testing.NewUserRealm(carol))
	if n := Endorse(cross(cur), hashA); n != 2 {
		t.Fatalf("second endorsement = %d, want 2", n)
	}
	mustPanic(t, "endorse unknown", func() { Endorse(cross(cur), hashC) })
}

func TestRevokeRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Anchor(cross(cur), hashA, "Report", "SUBJ", 30, "")
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "revoke by non-registrant", func() { Revoke(cross(cur), hashA, "nope") })
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, "revoke without reason", func() { Revoke(cross(cur), hashA, " ") })
	Revoke(cross(cur), hashA, "superseded by a corrected report")
	if Verify(hashA) {
		t.Fatalf("revoked receipt must not verify")
	}
	if !Exists(hashA) || Count() != 1 {
		t.Fatalf("revoked receipt must remain as a tombstone")
	}
	mustPanic(t, "double revoke", func() { Revoke(cross(cur), hashA, "again") })
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, "endorse revoked", func() { Endorse(cross(cur), hashA) })
}

func TestRiskBand(t *testing.T) {
	cases := []struct {
		risk int
		want string
	}{{-1, "invalid"}, {0, "low"}, {24, "low"}, {25, "moderate"}, {49, "moderate"},
		{50, "elevated"}, {74, "elevated"}, {75, "high"}, {100, "high"}, {101, "invalid"}}
	for _, c := range cases {
		if got := RiskBand(c.risk); got != c.want {
			t.Fatalf("RiskBand(%d) = %q, want %q", c.risk, got, c.want)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "No receipts yet") {
		t.Fatalf("empty Render should say so")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Anchor(cross(cur), hashA, "Review [draft] *v1*", "TO|KEN", 80, "")
	home := Render("")
	if !strings.Contains(home, "Receipts anchored: 1") || !strings.Contains(home, "high") {
		t.Fatalf("home Render missing summary: %s", home)
	}
	if strings.Contains(home, "TO|KEN") {
		t.Fatalf("subject was not escaped in Render")
	}
	detail := Render("receipt/" + hashA)
	if !strings.Contains(detail, hashA) || !strings.Contains(detail, "80/100") {
		t.Fatalf("detail Render missing fields: %s", detail)
	}
	if strings.Contains(detail, "[draft]") {
		t.Fatalf("title was not escaped in Render")
	}
	if !strings.Contains(Render("receipt/"+hashC), "No receipt anchored") {
		t.Fatalf("unknown receipt Render wrong")
	}
	if !strings.Contains(Render("how"), "Verify(hash)") {
		t.Fatalf("how Render missing instructions")
	}
}

func TestHashAtOutOfRange(t *testing.T) {
	reset()
	// HashAt is not a crossing function, so its panic is local and
	// is caught with recover rather than revive.
	for _, i := range []int{0, -1} {
		func() {
			defer func() {
				if recover() == nil {
					t.Fatalf("HashAt(%d): expected panic, got none", i)
				}
			}()
			HashAt(i)
		}()
	}
}
