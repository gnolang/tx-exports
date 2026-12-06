package susucircle

import "testing"

func TestRecipientIndex(t *testing.T) {
	tests := []struct {
		round, size int
		want        int
		err         error
	}{
		{1, 3, 0, nil},
		{3, 3, 2, nil},
		{7, 12, 6, nil},
		{12, 12, 11, nil},
		{0, 3, -1, ErrRoundOutOfRange},
		{4, 3, -1, ErrRoundOutOfRange},
		{-1, 5, -1, ErrRoundOutOfRange},
		{1, 2, -1, ErrRoundOutOfRange},
		{1, 13, -1, ErrRoundOutOfRange},
	}
	for _, tc := range tests {
		got, err := RecipientIndex(tc.round, tc.size)
		if got != tc.want || err != tc.err {
			t.Errorf("RecipientIndex(%d, %d) = (%d, %v), want (%d, %v)", tc.round, tc.size, got, err, tc.want, tc.err)
		}
	}
}

// Every member collects exactly once over a full rotation, and the two
// helpers agree with each other.
func TestScheduleIsAPermutation(t *testing.T) {
	for size := MinMembers; size <= MaxMembers; size++ {
		seen := make([]bool, size)
		for round := 1; round <= size; round++ {
			idx, err := RecipientIndex(round, size)
			if err != nil {
				t.Fatalf("size %d round %d: %v", size, round, err)
			}
			if seen[idx] {
				t.Fatalf("size %d: member %d collects twice", size, idx)
			}
			seen[idx] = true
			back, err := PayoutRound(idx, size)
			if err != nil || back != round {
				t.Fatalf("PayoutRound(%d, %d) = (%d, %v), want %d", idx, size, back, err, round)
			}
		}
	}
}

func TestPayoutRoundOutOfRange(t *testing.T) {
	for _, idx := range []int{-1, 3, 99} {
		if _, err := PayoutRound(idx, 3); err != ErrRoundOutOfRange {
			t.Errorf("PayoutRound(%d, 3): got %v", idx, err)
		}
	}
}

func TestIsRoundFunded(t *testing.T) {
	tests := []struct {
		paid, size int
		want       bool
	}{
		{0, 3, false},
		{2, 3, false},
		{3, 3, true},
		{4, 3, false}, // never treat an over-count as funded
		{0, 0, false},
	}
	for _, tc := range tests {
		if got := IsRoundFunded(tc.paid, tc.size); got != tc.want {
			t.Errorf("IsRoundFunded(%d, %d) = %v", tc.paid, tc.size, got)
		}
	}
	if !IsLastRound(5, 5) || IsLastRound(4, 5) {
		t.Error("IsLastRound is wrong")
	}
}
