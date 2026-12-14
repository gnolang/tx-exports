package permitcheck

import "testing"

// register is a stand-in for the Bureau's HasPermit: g1holder holds grass
// and opinion, g1minister holds all six permits.
func register(holder string, permitID string) bool {
	switch holder {
	case "g1holder":
		return permitID == "grass" || permitID == "opinion"
	case "g1minister":
		return true
	}
	return false
}

// counting wraps register and counts the lookups made.
func counting(calls *int) HasFn {
	return func(holder string, permitID string) bool {
		*calls++
		return register(holder, permitID)
	}
}

func TestRequire(t *testing.T) {
	cases := []struct {
		label   string
		has     HasFn
		holder  string
		permits []string
		want    string
	}{
		{"holder", register, "g1holder", []string{"grass"}, ""},
		{"holds both", register, "g1holder", []string{"grass", "opinion"}, ""},
		{"first missing", register, "g1holder", []string{"grass", "busy", "exit"}, "DENIED:BUSY_PERMIT_REQUIRED"},
		{"no permit", register, "g1other", []string{"grass"}, "DENIED:GRASS_PERMIT_REQUIRED"},
		{"empty holder", register, "", []string{"grass"}, "DENIED:GRASS_PERMIT_REQUIRED"},
		{"no register", nil, "g1holder", []string{"grass"}, DeniedNoRegister},
		{"no permit named", register, "g1holder", nil, DeniedBadPermit},
		{"bad permit", register, "g1holder", []string{"Grass"}, DeniedBadPermit},
		{"separator", register, "g1holder", []string{"grass", "gr/ss"}, DeniedBadPermit},
		{"long permit", register, "g1holder", []string{"abcdefghijklmnopq"}, DeniedBadPermit},
	}
	for _, c := range cases {
		if got := Require(c.has, c.holder, c.permits...); got != c.want {
			t.Fatalf("%s: want %q, got %q", c.label, c.want, got)
		}
	}
	// Too many permits named is refused before any lookup.
	calls := 0
	many := make([]string, MaxPermits+1)
	for i := range many {
		many[i] = "grass"
	}
	if got := Require(counting(&calls), "g1minister", many...); got != DeniedBadPermit || calls != 0 {
		t.Fatalf("too many: %q after %d lookups", got, calls)
	}
	// A malformed ID anywhere in the list is refused before any lookup.
	if got := Require(counting(&calls), "g1minister", "grass", "BAD"); got != DeniedBadPermit || calls != 0 {
		t.Fatalf("validation must come first: %q after %d lookups", got, calls)
	}
	// It stops at the first missing permit.
	Require(counting(&calls), "g1holder", "busy", "grass", "opinion")
	if calls != 1 {
		t.Fatalf("lookups after the first denial: %d", calls)
	}
}

func TestRequireAny(t *testing.T) {
	cases := []struct {
		label   string
		has     HasFn
		holder  string
		permits []string
		want    string
	}{
		{"one of", register, "g1holder", []string{"busy", "opinion"}, ""},
		{"none of", register, "g1holder", []string{"busy", "forms"}, DeniedAnyPermit},
		{"stranger", register, "g1other", []string{"grass", "opinion"}, DeniedAnyPermit},
		{"empty holder", register, "", []string{"grass"}, DeniedAnyPermit},
		{"no register", nil, "g1holder", []string{"grass"}, DeniedNoRegister},
		{"no permit named", register, "g1holder", nil, DeniedBadPermit},
		{"bad permit", register, "g1holder", []string{"grass", "x|y"}, DeniedBadPermit},
	}
	for _, c := range cases {
		if got := RequireAny(c.has, c.holder, c.permits...); got != c.want {
			t.Fatalf("%s: want %q, got %q", c.label, c.want, got)
		}
	}
	calls := 0
	RequireAny(counting(&calls), "g1holder", "grass", "opinion", "busy")
	if calls != 1 {
		t.Fatalf("RequireAny must stop at the first permit held: %d lookups", calls)
	}
}

func TestCount(t *testing.T) {
	all := []string{"grass", "opinion", "busy", "forms", "procrastinate", "exit"}
	if n := Count(register, "g1holder", all...); n != 2 {
		t.Fatalf("holder: %d", n)
	}
	if n := Count(register, "g1minister", all...); n != 6 {
		t.Fatalf("minister: %d", n)
	}
	if n := Count(register, "g1other", all...); n != 0 {
		t.Fatalf("stranger: %d", n)
	}
	if Count(nil, "g1holder", all...) != 0 || Count(register, "", all...) != 0 || Count(register, "g1holder") != 0 {
		t.Fatalf("no register, holder or permits must count 0")
	}
	// Duplicates count once and malformed IDs not at all.
	if n := Count(register, "g1holder", "grass", "grass", "GRASS", "opinion", "opinion"); n != 2 {
		t.Fatalf("duplicates: %d", n)
	}
	// At most MaxPermits entries are read.
	calls := 0
	long := make([]string, 0, 40)
	for i := 0; i < 40; i++ {
		long = append(long, string(rune('a'+i%26))+"x")
	}
	Count(counting(&calls), "g1minister", long...)
	if calls > MaxPermits {
		t.Fatalf("Count made %d lookups", calls)
	}
}

func TestTitle(t *testing.T) {
	want := []string{
		"Applicant",
		"Licensed Citizen",
		"Certified Nuisance",
		"Senior Loophole Officer",
		"Undersecretary of Technicalities",
		"Deputy Minister of Exceptions",
		"Minister Without Portfolio",
	}
	for n, w := range want {
		if got := Title(n); got != w {
			t.Fatalf("Title(%d) = %q, want %q", n, got, w)
		}
	}
	if Title(-1) != "Applicant" || Title(7) != "Minister Without Portfolio" || Title(1000) != "Minister Without Portfolio" {
		t.Fatalf("out-of-range counts")
	}
	if Title(Count(register, "g1holder", "grass", "opinion", "busy")) != "Certified Nuisance" {
		t.Fatalf("Title(Count(...))")
	}
}

func TestParseCredentialID(t *testing.T) {
	good := []struct {
		id      string
		version string
		code    string
		seq     int
	}{
		{"B404-V2-GRASS-12", "V2", "GRASS", 12},
		{"B404-V2-LATER-1", "V2", "LATER", 1},
		{"B404-V1-OPINION-404", "V1", "OPINION", 404},
	}
	for _, g := range good {
		v, c, n, ok := ParseCredentialID(g.id)
		if !ok || v != g.version || c != g.code || n != g.seq {
			t.Fatalf("%s: got (%q, %q, %d, %v)", g.id, v, c, n, ok)
		}
	}
	bad := []string{
		"", "B404", "B404-V2-GRASS", "B404-V2-GRASS-0", "B404-V2-GRASS-012", "B404-V2-GRASS--1",
		"B404-V2-grass-1", "B404-2-GRASS-1", "B404-V-GRASS-1", "B404-VX-GRASS-1", "B405-V2-GRASS-1",
		"B404-V2-GRASS-1-2", "B404-V2-GR/SS-1", "B404-V2-GRASS-1 ", "B404-V2-GRASS-9999999999",
		"B404-V2-ABCDEFGHIJKLMNOPQ-1",
	}
	for _, id := range bad {
		if v, c, n, ok := ParseCredentialID(id); ok || v != "" || c != "" || n != 0 {
			t.Fatalf("%q must not parse: (%q, %q, %d, %v)", id, v, c, n, ok)
		}
	}
}

func TestDenialNotice(t *testing.T) {
	if DenialNotice("") != "" {
		t.Fatalf("no denial, no notice")
	}
	tokens := []string{
		DeniedUserSignature, DeniedAnyPermit, DeniedNoRegister, DeniedBadPermit,
		"DENIED:GRASS_PERMIT_REQUIRED", "DENIED:SOMETHING_ELSE", "garbage",
	}
	seen := map[string]bool{}
	for _, tok := range tokens {
		n := DenialNotice(tok)
		if n == "" {
			t.Fatalf("%s: empty notice", tok)
		}
		seen[n] = true
	}
	if len(seen) != 6 {
		t.Fatalf("the two unknown tokens share the generic line; the rest differ: %d distinct", len(seen))
	}
	if n := DenialNotice("DENIED:GRASS_PERMIT_REQUIRED"); n != "Admission requires a Bureau 404 grass permit. Apply at the Bureau, be rejected, and find the loophole." {
		t.Fatalf("grass: %q", n)
	}
}
