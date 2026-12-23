package susucircle

import "testing"

func TestValidateTerms(t *testing.T) {
	tests := []struct {
		name         string
		size         int
		contribution int64
		want         error
	}{
		{"smallest circle", 3, MinContribution, nil},
		{"largest circle", 12, MaxContribution, nil},
		{"typical", 5, 1_000_000, nil},
		{"two people", 2, 1_000_000, ErrTooFewMembers},
		{"zero people", 0, 1_000_000, ErrTooFewMembers},
		{"negative size", -4, 1_000_000, ErrTooFewMembers},
		{"thirteen people", 13, 1_000_000, ErrTooManyMembers},
		{"dust", 4, MinContribution - 1, ErrContributionTooLow},
		{"zero contribution", 4, 0, ErrContributionTooLow},
		{"negative contribution", 4, -5, ErrContributionTooLow},
		{"absurd contribution", 4, MaxContribution + 1, ErrContributionTooBig},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := ValidateTerms(tc.size, tc.contribution); got != tc.want {
				t.Errorf("ValidateTerms(%d, %d) = %v, want %v", tc.size, tc.contribution, got, tc.want)
			}
		})
	}
}

func TestPotSize(t *testing.T) {
	tests := []struct {
		size         int
		contribution int64
		want         int64
	}{
		{3, 1_000, 3_000},
		{5, 250_000, 1_250_000},
		{12, MaxContribution, 12 * MaxContribution},
	}
	for _, tc := range tests {
		if got := PotSize(tc.size, tc.contribution); got != tc.want {
			t.Errorf("PotSize(%d, %d) = %d, want %d", tc.size, tc.contribution, got, tc.want)
		}
	}
}

func TestPotSizePanicsOnBadTerms(t *testing.T) {
	defer func() {
		if r := recover(); r == nil {
			t.Fatal("PotSize accepted a 2-member circle")
		}
	}()
	PotSize(2, 1_000)
}
