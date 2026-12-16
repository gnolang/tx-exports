package hive

import (
	"strings"
	"testing"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/wordlist/v1"
)

func TestForDayWraps(t *testing.T) {
	n := Count()
	if n != 365 {
		t.Fatalf("Count() = %d, want 365", n)
	}
	first, last, again := ForDay(0), ForDay(n-1), ForDay(n)
	if first.Number != 1 || last.Number != n || again.Number != n+1 {
		t.Errorf("numbers %d, %d, %d", first.Number, last.Number, again.Number)
	}
	if first.Letters() != again.Letters() || first.MaxScore != again.MaxScore {
		t.Errorf("day %d should repeat day 0: %+v vs %+v", n, again, first)
	}
	if first.Letters() == last.Letters() {
		t.Error("first and last puzzle are the same")
	}
	if ForDay(3*n+5).Letters() != ForDay(5).Letters() {
		t.Error("wrap is not periodic")
	}
}

func TestForDayRejectsNegative(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Error("ForDay(-1) did not panic")
		}
	}()
	ForDay(-1)
}

func TestScheduleIsWellFormed(t *testing.T) {
	seen := map[string]bool{}
	for d := 0; d < Count(); d++ {
		p := ForDay(d)
		key := p.Letters()
		switch {
		case len(p.Outer) != 6 || strings.IndexByte(p.Outer, p.Center) >= 0:
			t.Fatalf("day %d: bad letters %q", d, key)
		case p.Words < 20 || p.Words > 50 || p.Pangrams < 1 || p.MaxScore < p.Words:
			t.Fatalf("day %d: bad totals %+v", d, p)
		case seen[key]:
			t.Fatalf("day %d repeats puzzle %q", d, key)
		}
		for i := 1; i < 6; i++ {
			if p.Outer[i] <= p.Outer[i-1] {
				t.Fatalf("day %d: outer letters %q not sorted", d, p.Outer)
			}
		}
		seen[key] = true
	}
}

// TestPrecomputedTotals rescans the word list for several scheduled puzzles
// and compares the result with the totals stored in the schedule.
func TestPrecomputedTotals(t *testing.T) {
	for _, d := range []int{0, 1, 2, 90, 180, 270, 364} {
		p := ForDay(d)
		words, score, pangrams := 0, 0, 0
		wordlist.Each(func(w string) bool {
			if strings.Trim(w, p.Letters()) != "" || strings.IndexByte(w, p.Center) < 0 {
				return false
			}
			words++
			if len(w) == 4 {
				score++
			} else {
				score += len(w)
			}
			if coversAll(w, p.Letters()) {
				pangrams++
				score += 7
			}
			return false
		})
		if words != p.Words || score != p.MaxScore || pangrams != p.Pangrams {
			t.Errorf("day %d %s: scanned words/score/pangrams = %d/%d/%d, schedule says %d/%d/%d",
				d, p.Letters(), words, score, pangrams, p.Words, p.MaxScore, p.Pangrams)
		}
	}
}

func coversAll(w, letters string) bool {
	for i := 0; i < len(letters); i++ {
		if strings.IndexByte(w, letters[i]) < 0 {
			return false
		}
	}
	return true
}
