package proofmarklab

import (
	"strings"
	"testing"
)

func last() record {
	return records[len(records)-1]
}

func TestHuntFindsThePlantedBugAndShrinksIt(cur realm, t *testing.T) {
	for seed := uint64(1); seed <= 8; seed++ {
		id := Hunt(cross(cur), seed)
		r := last()
		if r.ID != id || r.Seed != seed || r.Fixed {
			t.Fatalf("seed %d: stored record does not match the call: %+v", seed, r.ID)
		}
		if !r.Found {
			t.Fatalf("seed %d: the planted bug was not found in %d sequences", seed, r.Runs)
		}
		if len(r.Steps) != 2 {
			t.Fatalf("seed %d: shortest failing sequence should have 2 steps, got %d: %s", seed, len(r.Steps), strings.Join(r.Steps, "; "))
		}
		if !strings.HasPrefix(r.Steps[0], "Mint(") || !strings.HasPrefix(r.Steps[1], "Transfer(") {
			t.Fatalf("seed %d: expected a mint then a transfer, got: %s", seed, strings.Join(r.Steps, "; "))
		}
		// The transfer must be from an actor to itself, and the amounts the smallest possible.
		if r.Steps[0] != "Mint(actor0, 1)" || r.Steps[1] != "Transfer(actor0, actor0, 1)" {
			t.Fatalf("seed %d: not fully shrunk: %s", seed, strings.Join(r.Steps, "; "))
		}
	}
}

func TestHuntFixedFindsNothing(cur realm, t *testing.T) {
	for seed := uint64(1); seed <= 4; seed++ {
		HuntFixed(cross(cur), seed)
		r := last()
		if r.Found || !r.Fixed || r.Runs != sequencesPerHunt {
			t.Fatalf("seed %d: the corrected ledger should pass every sequence: %s", seed, r.Failure)
		}
	}
}

func TestSameSeedSameResult(cur realm, t *testing.T) {
	Hunt(cross(cur), 77)
	a := last()
	Hunt(cross(cur), 77)
	b := last()
	if a.Runs != b.Runs || strings.Join(a.Steps, ";") != strings.Join(b.Steps, ";") || a.Shrinks != b.Shrinks {
		t.Fatalf("seed 77 gave two different results")
	}
}

func TestRenderShowsHuntsAndCounterexample(cur realm, t *testing.T) {
	id := Hunt(cross(cur), 5)
	home := Render("")
	if !strings.Contains(home, "# proofmark lab") || !strings.Contains(home, "bug found in 2 steps") {
		t.Fatalf("home page is missing the title or the result row")
	}
	page := Render("hunt/" + itoa(id))
	for _, want := range []string{"1. Mint(actor0, 1)", "2. Transfer(actor0, actor0, 1)", "Seed: 5", "should hold 1"} {
		if !strings.Contains(page, want) {
			t.Fatalf("hunt page is missing %q:\n%s", want, page)
		}
	}
	if !strings.Contains(Render("hunt/999999"), "Hunt not found") {
		t.Fatalf("an unknown hunt should say so")
	}
}

func TestOnlyTheLastHuntsAreKept(cur realm, t *testing.T) {
	for i := 0; i < keep+5; i++ {
		Hunt(cross(cur), uint64(i+1))
	}
	if len(records) != keep {
		t.Fatalf("expected %d stored hunts, got %d", keep, len(records))
	}
	if records[len(records)-1].ID != total {
		t.Fatalf("the newest hunt should be last")
	}
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for n > 0 {
		s = string(rune('0'+n%10)) + s
		n /= 10
	}
	return s
}
