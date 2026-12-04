package scoring

import "testing"

func TestReputationScoreAndTiers(t *testing.T) {
	if got := ReputationScore(0, 0, 0); got != 0 {
		t.Fatalf("expected 0, got %d", got)
	}
	if tier := RankTier(0); tier != "Newcomer" {
		t.Fatalf("expected Newcomer, got %s", tier)
	}

	// Unwon submissions cap participation points at 50
	if got := ReputationScore(0, 12, 0); got != 50 {
		t.Fatalf("expected capped 50, got %d", got)
	}
	if tier := RankTier(50); tier != "Apprentice" {
		t.Fatalf("expected Apprentice, got %s", tier)
	}

	// 1 win, 2 submissions, 2 GNOT earned => 100 + 20 + 50 = 170 (Builder)
	if got := ReputationScore(1, 2, 2_000_000); got != 170 {
		t.Fatalf("expected 170, got %d", got)
	}
	if tier := RankTier(170); tier != "Builder" {
		t.Fatalf("expected Builder, got %s", tier)
	}

	// 2 wins, 3 submissions (66% >= 50%), 4 GNOT => 200 + 30 + 100 + 40 = 370 (Veteran)
	if got := ReputationScore(2, 3, 4_000_000); got != 370 {
		t.Fatalf("expected 370, got %d", got)
	}
	if tier := RankTier(370); tier != "Veteran" {
		t.Fatalf("expected Veteran, got %s", tier)
	}

	if tier := RankTier(550); tier != "Grandmaster" {
		t.Fatalf("expected Grandmaster, got %s", tier)
	}
	if tier := RankTier(1200); tier != "Mythic" {
		t.Fatalf("expected Mythic, got %s", tier)
	}
}

func TestFormatUGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0 GNOT"},
		{1_000_000, "1 GNOT"},
		{1_500_000, "1.5 GNOT"},
		{250_000, "0.25 GNOT"},
		{1, "0.000001 GNOT"},
		{12_340_000, "12.34 GNOT"},
		{-500_000, "-0.5 GNOT"},
	}
	for _, tc := range cases {
		if got := FormatUGNOT(tc.in); got != tc.want {
			t.Fatalf("FormatUGNOT(%d) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestValidators(t *testing.T) {
	if err := ValidateTitle("abc"); err == nil {
		t.Fatal("expected error for short title")
	}
	if err := ValidateTitle("Build a Gno Escrowed Bounty Realm"); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if err := ValidateProofURL("http://insecure.example"); err == nil {
		t.Fatal("expected error for http URL")
	}
	if err := ValidateProofURL("https://github.com/AIsuyue/pulsebounty/pull/1"); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if err := ValidateProofURL("gno.land/r/demo/example"); err != nil {
		t.Fatalf("unexpected error for gno.land path: %v", err)
	}
}
