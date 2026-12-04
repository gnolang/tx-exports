package potlogic

import "testing"

func TestValidateName(t *testing.T) {
	if err := ValidateName("Friday Samity"); err != nil {
		t.Errorf("valid name rejected: %v", err)
	}
	if err := ValidateName(""); err == nil {
		t.Error("empty name accepted")
	}
	if err := ValidateName("bad|name"); err == nil {
		t.Error("name containing '|' accepted")
	}
	long := "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" // 49 chars
	if err := ValidateName(long); err == nil {
		t.Error("49-char name accepted")
	}
}

func TestValidateCircleParams(t *testing.T) {
	if err := ValidateCircleParams("Crew", 1_000_000, 2); err != nil {
		t.Errorf("minimum valid params rejected: %v", err)
	}
	if err := ValidateCircleParams("Crew", 100_000_000_000, 12); err != nil {
		t.Errorf("maximum valid params rejected: %v", err)
	}
	if err := ValidateCircleParams("Crew", 999_999, 3); err == nil {
		t.Error("deposit below 1 GNOT accepted")
	}
	if err := ValidateCircleParams("Crew", 100_000_000_001, 3); err == nil {
		t.Error("deposit above cap accepted")
	}
	if err := ValidateCircleParams("Crew", 1_000_000, 1); err == nil {
		t.Error("1-member circle accepted")
	}
	if err := ValidateCircleParams("Crew", 1_000_000, 13); err == nil {
		t.Error("13-member circle accepted")
	}
}

func TestValidateContribution(t *testing.T) {
	if err := ValidateContribution(5_000_000, 5_000_000); err != nil {
		t.Errorf("exact contribution rejected: %v", err)
	}
	if err := ValidateContribution(4_999_999, 5_000_000); err == nil {
		t.Error("underpayment accepted")
	}
	if err := ValidateContribution(5_000_001, 5_000_000); err == nil {
		t.Error("overpayment accepted")
	}
	if err := ValidateContribution(0, 5_000_000); err == nil {
		t.Error("zero contribution accepted")
	}
}

func TestPotSize(t *testing.T) {
	if got := PotSize(1_000_000, 4); got != 4_000_000 {
		t.Errorf("PotSize(1 GNOT, 4) = %d, want 4000000", got)
	}
	if got := PotSize(2_500_000, 3); got != 7_500_000 {
		t.Errorf("PotSize(2.5 GNOT, 3) = %d, want 7500000", got)
	}
}

func TestRecipientForRound(t *testing.T) {
	cases := []struct {
		round, members, want int
	}{
		{1, 3, 0},
		{2, 3, 1},
		{3, 3, 2},
		{4, 3, -1}, // beyond the last round
		{0, 3, -1}, // rounds are 1-based
		{1, 0, -1}, // empty circle
	}
	for _, c := range cases {
		if got := RecipientForRound(c.round, c.members); got != c.want {
			t.Errorf("RecipientForRound(%d, %d) = %d, want %d", c.round, c.members, got, c.want)
		}
	}
}

func TestIsFinalRound(t *testing.T) {
	if !IsFinalRound(3, 3) {
		t.Error("round 3 of 3 should be final")
	}
	if IsFinalRound(2, 3) {
		t.Error("round 2 of 3 should not be final")
	}
	if IsFinalRound(0, 0) {
		t.Error("empty circle has no final round")
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1_000_000, "1 GNOT"},
		{1_500_000, "1.5 GNOT"},
		{2_250_000, "2.25 GNOT"},
		{1_000_001, "1.000001 GNOT"},
		{12_000_000, "12 GNOT"},
		{-3_000_000, "-3 GNOT"},
	}
	for _, c := range cases {
		if got := FormatGNOT(c.in); got != c.want {
			t.Errorf("FormatGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}
