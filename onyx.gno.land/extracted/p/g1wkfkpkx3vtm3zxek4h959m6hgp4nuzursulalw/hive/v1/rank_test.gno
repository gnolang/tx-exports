package hive

import "testing"

func TestRankOfBoundaries(t *testing.T) {
	tests := []struct {
		score, max int
		want       string
	}{
		{0, 100, "Stranger"}, {4, 100, "Stranger"}, {5, 100, "Patron"},
		{14, 100, "Patron"}, {15, 100, "Regular"}, {29, 100, "Regular"},
		{30, 100, "Storyteller"}, {49, 100, "Storyteller"}, {50, 100, "Bard"},
		{69, 100, "Bard"}, {70, 100, "Wordsmith"}, {99, 100, "Wordsmith"},
		{100, 100, "Cask Master"}, {120, 100, "Cask Master"},
		// thresholds are exact, not rounded: 5% of 34 is 1.7
		{1, 34, "Stranger"}, {2, 34, "Patron"},
		// a puzzle with no answers never ranks above the bottom
		{0, 0, "Stranger"},
	}
	for _, tc := range tests {
		if got := RankOf(tc.score, tc.max).Name; got != tc.want {
			t.Errorf("RankOf(%d, %d) = %s, want %s", tc.score, tc.max, got, tc.want)
		}
	}
}

func TestRanksAreOrderedAndCopied(t *testing.T) {
	rs := Ranks()
	if len(rs) != 7 || rs[0].MinPercent != 0 || rs[6].MinPercent != 100 {
		t.Fatalf("unexpected rank table %v", rs)
	}
	for i := 1; i < len(rs); i++ {
		if rs[i].MinPercent <= rs[i-1].MinPercent {
			t.Errorf("%s is not above %s", rs[i].Name, rs[i-1].Name)
		}
	}
	rs[0].Name = "changed"
	if Ranks()[0].Name != "Stranger" {
		t.Error("Ranks exposes the internal table")
	}
}
