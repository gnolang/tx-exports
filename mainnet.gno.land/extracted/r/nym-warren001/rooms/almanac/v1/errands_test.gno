package almanac

import (
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
)

// Every page asks for something, takes at least one item (so that the leaf
// it gives always fits in the player's hands), takes only items their room
// makes again for the same player, and fits the kit's limits with the
// longest week number a chain will reach in a century.
func TestPages(t *testing.T) {
	renewable := map[string]bool{tinker + " lens": true, belfry + " rubbing": true}
	const wk = "99999"
	for i := int64(0); i < pages; i++ {
		wants, where := page(i)
		if len(wants) == 0 || len(wants) > kit.MaxTakes-1 {
			t.Errorf("page %d wants %d things", i, len(wants))
		}
		takes := 0
		for _, x := range wants {
			if x.what == "" || !kit.IsWord(x.kind, kit.MaxKind) {
				t.Errorf("page %d: %+v", i, x)
			}
			if !x.keep {
				takes++
				if !renewable[x.issuer+" "+x.kind] {
					t.Errorf("page %d takes a %s from %s, which its room makes once per player", i, x.kind, x.issuer)
				}
			}
		}
		if takes == 0 {
			t.Errorf("page %d takes nothing, so a full-handed player's leaf would fall to the floor", i)
		}
		next, _ := page((i + 1) % pages)
		for _, l := range []string{
			"The Almanac lies open at week " + wk + ". The page asks for " + list(wants) + ".",
			where,
			"Next week's page asks for " + list(next) + ". This one turns in 172300 blocks (about 7 days).",
			"The page for week " + wk + " asks for " + list(wants) + ".",
			"(" + hint(wants) + ")",
			"(" + hint(wants) + " and leaf: the Almanac writes each new week into the leaf you carry)",
			"Bring your leaf too: " + hint(wants) + " and leaf. The Almanac writes each new week into the leaf you carry.",
			"Name what you bring: " + hint(wants) + " and leaf.",
			"Your streak: 9999. You missed last week's page; bring this one and the Almanac forgives that week, once.",
			"Your streak: 9999. The Almanac has forgiven one missed week of it already; miss another and it starts again.",
			"The Almanac takes the brass lens and the bell rubbing, week " + wk + ", and writes your name on the page for week " + wk + ".",
		} {
			if len(l) > kit.MaxLineLen || kit.Clean(l, kit.MaxLineLen) != l {
				t.Errorf("page %d: a line of %d bytes, or not clean: %s", i, len(l), l)
			}
		}
		for _, x := range wants {
			if l := "Still missing: " + x.what + ". " + where; len(l) > kit.MaxLineLen {
				t.Errorf("page %d: a line of %d bytes: %s", i, len(l), l)
			}
		}
	}
	// What a leaf and a rubbing are called, at their longest.
	if n := "leaf of week " + wk + ", streak 9999"; len(n) > kit.MaxItemName {
		t.Errorf("leaf name of %d bytes", len(n))
	}
	if n := "bell rubbing, week " + wk; len(n) > kit.MaxItemName {
		t.Errorf("rubbing name of %d bytes", len(n))
	}
	// Week n asks for page n % pages, and the cycle is six weeks long.
	if pages != 6 {
		t.Errorf("pages = %d", pages)
	}
}

func TestHelpers(t *testing.T) {
	for _, c := range []struct {
		n    int64
		want string
	}{{0, "under an hour"}, {1025, "under an hour"}, {1026, "about an hour"}, {1500, "about an hour"}, {1600, "about 2 hours"}, {47000, "about 46 hours"}, {49000, "about 2 days"}, {172300, "about 7 days"}} {
		if got := days(c.n); got != c.want {
			t.Errorf("days(%d) = %q, want %q", c.n, got, c.want)
		}
	}
	if !suffix("bell rubbing, week 12", " week 12") || suffix("bell rubbing, week 112", " week 12") || suffix("12", " week 12") {
		t.Error("suffix")
	}
	if got := and(and("", "a"), "b"); got != "a and b" {
		t.Errorf("and: %q", got)
	}
	w0, _ := page(0)
	w3, _ := page(3)
	if hint(w0) != "present lens" || hint(w3) != "present lens and rubbing" {
		t.Errorf("hints: %q, %q", hint(w0), hint(w3))
	}
}
