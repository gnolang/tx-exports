package rankroom

import "testing"

// Tally must not be trusted on a single example: each property below is a case
// the plain "count first preferences" rule would get wrong.

func TestPluralityWouldElectTheWrongOption(t *testing.T) {
	// Votes: A=4, B=3, C=3. Plurality elects A. IRV: C is eliminated, its
	// ballots go to B, so B wins 6:4 — a different answer, on purpose.
	ids := []int{1, 2, 3}
	ballots := [][]int{
		{1}, {1}, {1}, {1},
		{2}, {2}, {2},
		{3, 2}, {3, 2}, {3, 2},
	}
	w, rounds := Tally(ids, ballots)
	if w != 2 {
		t.Fatalf("winner = %d, want 2", w)
	}
	if len(rounds) != 2 {
		t.Fatalf("rounds = %d, want 2", len(rounds))
	}
	if rounds[0].Eliminated != 3 {
		t.Fatalf("round 1 eliminated %d, want 3", rounds[0].Eliminated)
	}
	if rounds[1].Counts[0] != 4 || rounds[1].Counts[1] != 6 {
		t.Fatalf("round 2 counts = %v, want [4 6]", rounds[1].Counts)
	}
}

func TestMajorityWinsOnTheFirstRound(t *testing.T) {
	ids := []int{1, 2}
	ballots := [][]int{{1}, {1}, {2}}
	w, rounds := Tally(ids, ballots)
	if w != 1 || len(rounds) != 1 || rounds[0].Winner != 1 {
		t.Fatalf("got winner %d rounds %d, want 1 in one round", w, len(rounds))
	}
}

func TestTieForLastDropsTheHigherID(t *testing.T) {
	// A=1, B=1, C=2 -> C leads but has no majority; A and B tie for last.
	// The rule says the higher ID (B) drops, so A survives into round 2.
	ids := []int{1, 2, 3}
	ballots := [][]int{{1}, {2}, {3}, {3}}
	_, rounds := Tally(ids, ballots)
	if rounds[0].Eliminated != 2 {
		t.Fatalf("eliminated %d, want 2 (higher id of the tied pair)", rounds[0].Eliminated)
	}
}

func TestExhaustedBallotsAreDroppedNotCounted(t *testing.T) {
	// The {3} ballot cannot transfer anywhere once 3 is out, so round 2 has
	// 2 live ballots, not 3 — the majority threshold moves with it.
	ids := []int{1, 2, 3}
	ballots := [][]int{{1}, {2}, {3}}
	_, rounds := Tally(ids, ballots)
	if len(rounds) < 2 {
		t.Fatalf("rounds = %d, want >= 2", len(rounds))
	}
	if rounds[1].Total != 2 || rounds[1].Exhausted != 1 {
		t.Fatalf("round 2 total=%d exhausted=%d, want 2 and 1", rounds[1].Total, rounds[1].Exhausted)
	}
}

func TestSingleOptionWinsWithoutBallotsMajority(t *testing.T) {
	w, rounds := Tally([]int{7}, [][]int{{7}})
	if w != 7 || rounds[0].Winner != 7 {
		t.Fatalf("winner = %d, want 7", w)
	}
}

func TestEmptyInputsDecideNothing(t *testing.T) {
	if w, _ := Tally(nil, [][]int{{1}}); w != -1 {
		t.Fatalf("no options -> winner %d, want -1", w)
	}
	if w, _ := Tally([]int{1}, nil); w != -1 {
		t.Fatalf("no ballots -> winner %d, want -1", w)
	}
	if w, _ := Tally([]int{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17}, [][]int{{1}}); w != -1 {
		t.Fatalf("over cap -> winner %d, want -1", w)
	}
}

func TestCheckRankingRejectsEveryBadShape(t *testing.T) {
	ids := []int{1, 2}
	cases := []struct {
		ranking []int
		want    string
	}{
		{nil, "must rank at least one"},
		{[]int{1, 1}, "duplicate"},
		{[]int{1, 2, 1}, "duplicate"},
		{[]int{9}, "does not have"},
		{[]int{1, 2, 3}, "cannot rank more"},
	}
	for _, c := range cases {
		got := CheckRanking(c.ranking, ids)
		if got == "" {
			t.Fatalf("CheckRanking(%v) accepted a bad ballot", c.ranking)
		}
		if !contains(got, c.want) {
			t.Fatalf("CheckRanking(%v) = %q, want it to mention %q", c.ranking, got, c.want)
		}
	}
	if msg := CheckRanking([]int{2}, ids); msg != "" {
		t.Fatalf("legal ballot rejected: %s", msg)
	}
	if msg := CheckRanking([]int{2, 1}, ids); msg != "" {
		t.Fatalf("legal full ballot rejected: %s", msg)
	}
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func TestParseRankingStrictness(t *testing.T) {
	ok := map[string][]int{
		"1":     {1},
		"3,1,2": {3, 1, 2},
		" 2 , 3": {2, 3},
		"10":    {10},
	}
	for s, want := range ok {
		got, msg := ParseRanking(s)
		if msg != "" {
			t.Fatalf("ParseRanking(%q) rejected: %s", s, msg)
		}
		if len(got) != len(want) {
			t.Fatalf("ParseRanking(%q) = %v, want %v", s, got, want)
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("ParseRanking(%q) = %v, want %v", s, got, want)
			}
		}
	}
	bad := []string{"", "1,,2", "1,", ",1", "a", "1,a", "0", "1,0", "-1", "1 2", "1234567890"}
	for _, s := range bad {
		if _, msg := ParseRanking(s); msg == "" {
			t.Fatalf("ParseRanking(%q) accepted a bad ranking", s)
		}
	}
}
