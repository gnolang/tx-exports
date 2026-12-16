package hive

import "testing"

// certified is a nine-letter pangram for this hive.
var hive = Puzzle{Number: 1, Center: 'e', Outer: "cdfirt"}

func TestCheckPoints(t *testing.T) {
	tests := []struct {
		word    string
		points  int
		pangram bool
	}{
		{"tied", 1, false},        // four letters score one point
		{"fired", 5, false},       // longer words score their length
		{"certified", 16, true},   // nine letters + 7 pangram bonus
	}
	for _, tc := range tests {
		pts, pan, err := Check(hive, tc.word)
		if err != nil || pts != tc.points || pan != tc.pangram {
			t.Errorf("Check(%q) = %d, %v, %v; want %d, %v, nil", tc.word, pts, pan, err, tc.points, tc.pangram)
		}
	}
}

func TestCheckReturnsEachRulesError(t *testing.T) {
	tests := []struct {
		word string
		want error
	}{
		{"fee", ErrTooShort},
		{"", ErrTooShort},
		{"zebra", ErrBadLetter},
		{"TIED", ErrBadLetter},
		{"dirt", ErrNoCenter},
		{"ctrfed", ErrNotWord},
	}
	for _, tc := range tests {
		if _, _, err := Check(hive, tc.word); err != tc.want {
			t.Errorf("Check(%q) error = %v, want %v", tc.word, err, tc.want)
		}
	}
}

func TestCheckReportsFirstBrokenRule(t *testing.T) {
	// each word breaks every rule from the named one onward
	for word, want := range map[string]error{"zz": ErrTooShort, "zzzz": ErrBadLetter, "dddd": ErrNoCenter} {
		if _, _, err := Check(hive, word); err != want {
			t.Errorf("Check(%q) error = %v, want %v", word, err, want)
		}
	}
}
