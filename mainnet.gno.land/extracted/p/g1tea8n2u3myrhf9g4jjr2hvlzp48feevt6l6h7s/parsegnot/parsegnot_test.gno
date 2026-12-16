package parsegnot

import "testing"

func TestParseGNOT(t *testing.T) {
	cases := []struct {
		in   string
		want int64
		ok   bool
	}{
		{"1", 1_000_000, true},
		{"0", 0, true},
		{"0.5", 500_000, true},
		{"2.000001", 2_000_001, true},
		{"0.000001", 1, true},
		{"12.345678", 12_345_678, true},
		{"1.", 1_000_000, true},
		{".5", 500_000, true},
		{"+1", 1_000_000, true},
		{" 1.5 ", 1_500_000, true},
		{"0001.20", 1_200_000, true},
		{"9223372036854.775807", 9223372036854775807, true},
		{"9223372036854.775808", 0, false},
		{"9223372036855", 0, false},
		{"12345678901234", 0, false},
		{"-1", 0, false},
		{"-0.5", 0, false},
		{"", 0, false},
		{"   ", 0, false},
		{"+", 0, false},
		{"-", 0, false},
		{".", 0, false},
		{"+.", 0, false},
		{"1.2.3", 0, false},
		{"0.1234567", 0, false},
		{"abc", 0, false},
		{"1a", 0, false},
		{"1,5", 0, false},
		{"1 0", 0, false},
		{"１２３", 0, false},
	}
	for _, c := range cases {
		got, err := ParseGNOT(c.in)
		if c.ok {
			if err != nil {
				t.Errorf("ParseGNOT(%q): unexpected error %v", c.in, err)
			} else if got != c.want {
				t.Errorf("ParseGNOT(%q) = %d, want %d", c.in, got, c.want)
			}
		} else if err == nil {
			t.Errorf("ParseGNOT(%q) = %d, want error", c.in, got)
		}
	}
}
