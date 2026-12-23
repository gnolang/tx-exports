package susucircle

import "testing"

func TestReliabilityScore(t *testing.T) {
	tests := []struct {
		name                    string
		onTime, late, defaulted int
		want                    int
	}{
		{"no history", 0, 0, 0, NoScore},
		{"perfect", 7, 0, 0, 100},
		{"one late in four", 3, 1, 0, 87},
		{"all late", 0, 5, 0, 50},
		{"one default in four", 3, 0, 1, 75},
		{"late and default", 3, 1, 1, 70},
		{"only defaults", 0, 0, 3, 0},
		{"negative counts ignored", -5, 2, -1, 50},
	}
	for _, tc := range tests {
		if got := ReliabilityScore(tc.onTime, tc.late, tc.defaulted); got != tc.want {
			t.Errorf("%s: ReliabilityScore(%d, %d, %d) = %d, want %d",
				tc.name, tc.onTime, tc.late, tc.defaulted, got, tc.want)
		}
	}
}

func TestReliabilityBadge(t *testing.T) {
	tests := []struct {
		score int
		want  string
	}{
		{NoScore, "🆕 new"},
		{100, "🟢 100%"},
		{90, "🟢 90%"},
		{89, "🟡 89%"},
		{60, "🟡 60%"},
		{59, "🔴 59%"},
		{0, "🔴 0%"},
	}
	for _, tc := range tests {
		if got := ReliabilityBadge(tc.score); got != tc.want {
			t.Errorf("ReliabilityBadge(%d) = %q, want %q", tc.score, got, tc.want)
		}
	}
}
