package roundpot

import (
	"chain"
	"testing"
)

func TestValidTitle(t *testing.T) {
	good := []string{
		"Friday round",
		"Round 1",
		"Don't stop believin'",
		"Ale & songs!",
		"a",
	}
	for _, title := range good {
		if !validTitle(title) {
			t.Fatalf("validTitle(%q) = false, want true", title)
		}
	}
	bad := []string{
		"",
		"has [brackets]",
		"has #hash",
		"has *star*",
		"has `backtick`",
		"has /slash",
		"has <angle>",
		"has $dollar",
		"emoji 🍺",
	}
	for _, title := range bad {
		if validTitle(title) {
			t.Fatalf("validTitle(%q) = true, want false", title)
		}
	}
	long := ""
	for i := 0; i < 65; i++ {
		long += "a"
	}
	if validTitle(long) {
		t.Fatalf("validTitle(65 chars) = true, want false")
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := [][2]string{
		{"0", "0 GNOT"},
		{"1000000", "1 GNOT"},
		{"1500000", "1.5 GNOT"},
		{"1234560", "1.23456 GNOT"},
		{"2500000", "2.5 GNOT"},
		{"1000001", "1.000001 GNOT"},
		{"1001000", "1.001 GNOT"},
	}
	for _, c := range cases {
		// Parse the input with a tiny hand-rolled atoi: the test file
		// has no strconv import need beyond this, keep it simple.
		var n int64
		for _, ch := range c[0] {
			n = n*10 + int64(ch-'0')
		}
		if got := formatGNOT(n); got != c[1] {
			t.Fatalf("formatGNOT(%s) = %q, want %q", c[0], got, c[1])
		}
	}
}

func TestAddContributionMerges(t *testing.T) {
	r := round{id: 0}
	a := chain.PackageAddress("gno.land/r/demo/alice")
	b := chain.PackageAddress("gno.land/r/demo/bob")
	other := chain.PackageAddress("gno.land/r/demo/carol")
	addContribution(&r, a, 1000000)
	addContribution(&r, a, 500000)
	addContribution(&r, b, 2000000)
	if got := contributionOf(r, a); got != 1500000 {
		t.Fatalf("contributionOf(a) = %d, want 1500000", got)
	}
	if got := contributionOf(r, b); got != 2000000 {
		t.Fatalf("contributionOf(b) = %d, want 2000000", got)
	}
	if len(r.contribs) != 2 {
		t.Fatalf("len(contribs) = %d, want 2 (merged)", len(r.contribs))
	}
	if got := contributionOf(r, other); got != 0 {
		t.Fatalf("contributionOf(unknown) = %d, want 0", got)
	}
}

func TestRoundIndex(t *testing.T) {
	rounds = []round{{id: 0}, {id: 1}}
	if got := roundIndex(0); got != 0 {
		t.Fatalf("roundIndex(0) = %d, want 0", got)
	}
	if got := roundIndex(1); got != 1 {
		t.Fatalf("roundIndex(1) = %d, want 1", got)
	}
	if got := roundIndex(2); got != -1 {
		t.Fatalf("roundIndex(2) = %d, want -1", got)
	}
	if got := roundIndex(-1); got != -1 {
		t.Fatalf("roundIndex(-1) = %d, want -1", got)
	}
	rounds = nil
}

func TestRenderEmpty(cur realm, t *testing.T) {
	rounds = nil
	res := Render(cross(cur), "")
	if res == "" {
		t.Fatalf("Render(\"\") returned empty string")
	}
	// Empty board must say so.
	found := false
	for i := 0; i+len("No rounds yet") <= len(res); i++ {
		if res[i:i+len("No rounds yet")] == "No rounds yet" {
			found = true
			break
		}
	}
	if !found {
		t.Fatalf("Render(\"\") = %q, want it to mention no rounds", res)
	}
}

func TestRenderUnknownPage(cur realm, t *testing.T) {
	rounds = nil
	res := Render(cross(cur), "round/99")
	found := false
	for i := 0; i+len("Round not found") <= len(res); i++ {
		if res[i:i+len("Round not found")] == "Round not found" {
			found = true
			break
		}
	}
	if !found {
		t.Fatalf("Render(\"round/99\") = %q, want 'Round not found'", res)
	}
	res = Render(cross(cur), "round/notanumber")
	found = false
	for i := 0; i+len("Round not found") <= len(res); i++ {
		if res[i:i+len("Round not found")] == "Round not found" {
			found = true
			break
		}
	}
	if !found {
		t.Fatalf("Render(\"round/notanumber\") = %q, want 'Round not found'", res)
	}
}
