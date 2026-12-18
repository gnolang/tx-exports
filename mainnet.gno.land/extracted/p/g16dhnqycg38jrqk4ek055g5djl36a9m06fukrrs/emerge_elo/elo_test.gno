package emerge_elo

import "testing"

func TestExpectedScoreSymmetry(t *testing.T) {
	if ExpectedScorePermille(1000, 1000) != 500 {
		t.Fatalf("equal ratings should yield 500, got %d", ExpectedScorePermille(1000, 1000))
	}
	for _, pair := range [][2]int{{1000, 1200}, {1350, 980}, {900, 1900}, {1125, 1175}} {
		a, b := pair[0], pair[1]
		sum := ExpectedScorePermille(a, b) + ExpectedScorePermille(b, a)
		if sum != 1000 {
			t.Fatalf("asymmetric expected score for %d vs %d: sum=%d", a, b, sum)
		}
	}
}

func TestNextRatingProgression(t *testing.T) {
	next, delta := NextRating(1000, 1000, 0, true, false, 15, 4, 6)
	if delta <= 20 || next != 1000+delta {
		t.Fatalf("expected positive placement win delta > 20, got next=%d delta=%d", next, delta)
	}
	lossNext, lossDelta := NextRating(1000, 1000, 12, false, false, 3, 10, 1)
	if lossDelta >= 0 || lossNext >= 1000 {
		t.Fatalf("expected negative delta on loss, got next=%d delta=%d", lossNext, lossDelta)
	}
	floorNext, _ := NextRating(105, 1800, 2, false, false, 0, 15, 0)
	if floorNext < MinRating {
		t.Fatalf("rating dropped below floor: %d", floorNext)
	}
}

func TestRankTiers(t *testing.T) {
	if RankTier(920) != "BRONZE" || RankTier(1000) != "SILVER" || RankTier(1200) != "GOLD" || RankTier(1320) != "DIAMOND" || RankTier(1550) != "APEX" {
		t.Fatalf("unexpected tier mapping")
	}
}

func TestValidation(t *testing.T) {
	if err := ValidateCallsign("Hopper_42"); err != nil {
		t.Fatalf("valid callsign rejected: %v", err)
	}
	if err := ValidateCallsign("bad|pipe"); err == nil {
		t.Fatalf("pipe character must be rejected")
	}
	if err := ValidateCallsign(" leading"); err == nil {
		t.Fatalf("leading space must be rejected")
	}
	if !IsValidHexColor("#3ec1ff") || IsValidHexColor("3ec1ff") || IsValidHexColor("#12345g") {
		t.Fatalf("hex color validation failed")
	}
	if err := ValidateMatchStats("maple", "ffa", 20, 8, 7, 2250); err != nil {
		t.Fatalf("valid match stats rejected: %v", err)
	}
	if err := ValidateMatchStats("garden", "zones", 14, 5, 6, 1500); err != nil {
		t.Fatalf("garden/zones match stats rejected: %v", err)
	}
	if err := ValidateMatchStats("sandpit", "br", 6, 1, 4, 900); err != nil {
		t.Fatalf("battle royale on the sandpit should be valid: %v", err)
	}
	if err := ValidateMatchStats("desk", "tdm", 10, 3, 4, 1000); err != nil {
		t.Fatalf("desk/tdm match stats rejected: %v", err)
	}
	if err := ValidateClanTag("HOP9"); err != nil || ValidateClanTag("bad") == nil || ValidateClanTag("A") == nil {
		t.Fatalf("clan tag validation failed")
	}
	if err := ValidateClanName("Emerald Squad"); err != nil || ValidateClanName("x") == nil {
		t.Fatalf("clan name validation failed")
	}
	if err := ValidateMatchStats("maple", "ffa", 5, 2, 9, 500); err == nil {
		t.Fatalf("streak > kills must be rejected")
	}
	if err := ValidateMatchStats("unknown", "ffa", 1, 1, 1, 100); err == nil {
		t.Fatalf("unknown map must be rejected")
	}
}
