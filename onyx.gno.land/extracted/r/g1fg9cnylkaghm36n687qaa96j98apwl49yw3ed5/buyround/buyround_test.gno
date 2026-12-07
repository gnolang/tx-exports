package buyround

import "testing"

var (
	sponsor = address("g1sponsor00000000000000000000000000000")
	guest   = address("g1guest0000000000000000000000000000000")
	guest2  = address("g1guest2000000000000000000000000000000")
)

func reset(t *testing.T) {
	rounds = nil
	hallOfFame = make(map[address]int64)
	hallOrder = nil
	totalCupsServed = 0
	totalRounds = 0
	recentClaims = nil
}

func gnot(n int64) int64 { return n * CupPrice }

func TestBuyRoundStartsRound(t *testing.T) {
	reset(t)
	id, err := applyBuyRound(sponsor, gnot(5), "Cheers!")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if id != 1 {
		t.Fatalf("expected round 1, got %d", id)
	}
	r := currentRound()
	if r == nil {
		t.Fatal("expected an open round")
	}
	if r.Pot != gnot(5) || cupsLeft(r) != 5 {
		t.Fatalf("expected pot 5 GNOT / 5 cups, got pot %d", r.Pot)
	}
	if GetSponsored(sponsor) != gnot(5) {
		t.Fatalf("hall of fame not updated: %d", GetSponsored(sponsor))
	}
}

func TestBuyRoundTooSmall(t *testing.T) {
	reset(t)
	if _, err := applyBuyRound(sponsor, CupPrice-1, ""); err == nil {
		t.Fatal("expected error for buy-in below one cup")
	}
	if len(rounds) != 0 {
		t.Fatal("no round should have started")
	}
}

func TestBuyRoundMessageTooLong(t *testing.T) {
	reset(t)
	long := ""
	for i := 0; i < MaxMessageLen+1; i++ {
		long += "a"
	}
	if _, err := applyBuyRound(sponsor, gnot(1), long); err == nil {
		t.Fatal("expected error for over-long message")
	}
}

func TestCoSponsorTopsUpSameRound(t *testing.T) {
	reset(t)
	applyBuyRound(sponsor, gnot(2), "first")
	id, err := applyBuyRound(guest, gnot(3), "me too")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if id != 1 || totalRounds != 1 {
		t.Fatalf("expected same round 1, got id %d rounds %d", id, totalRounds)
	}
	r := currentRound()
	if len(r.Sponsors) != 2 || r.Pot != gnot(5) {
		t.Fatalf("expected 2 sponsors and pot 5 GNOT, got %d sponsors pot %d", len(r.Sponsors), r.Pot)
	}
}

func TestClaimCup(t *testing.T) {
	reset(t)
	applyBuyRound(sponsor, gnot(3), "")
	if _, err := applyClaim(guest); err != nil {
		t.Fatalf("unexpected claim error: %v", err)
	}
	r := currentRound()
	if r.Pot != gnot(2) || r.CupsClaimed != 1 || totalCupsServed != 1 {
		t.Fatalf("bad state after claim: pot %d claimed %d total %d", r.Pot, r.CupsClaimed, totalCupsServed)
	}
	if _, err := applyClaim(guest); err == nil {
		t.Fatal("expected error on second claim in same round")
	}
	if _, err := applyClaim(guest2); err != nil {
		t.Fatalf("a different guest should be able to claim: %v", err)
	}
}

func TestClaimNoRound(t *testing.T) {
	reset(t)
	if _, err := applyClaim(guest); err == nil {
		t.Fatal("expected error claiming with no open round")
	}
}

func TestSponsorCannotClaimFirstCup(t *testing.T) {
	reset(t)
	applyBuyRound(sponsor, gnot(2), "")
	if _, err := applyClaim(sponsor); err == nil {
		t.Fatal("sponsor must not drink the first cup of their own round")
	}
	if _, err := applyClaim(guest); err != nil {
		t.Fatalf("guest claim failed: %v", err)
	}
	if _, err := applyClaim(sponsor); err != nil {
		t.Fatalf("sponsor should be able to claim after the first cup: %v", err)
	}
}

func TestRoundRolloverCarriesDust(t *testing.T) {
	reset(t)
	// Round 1: 1.5 GNOT in, one cup claimed, 0.5 GNOT dust remains.
	applyBuyRound(sponsor, gnot(1)+CupPrice/2, "")
	if _, err := applyClaim(guest); err != nil {
		t.Fatalf("claim failed: %v", err)
	}
	if currentRound() != nil {
		t.Fatal("round should be closed with only dust left")
	}
	// Next buy opens round 2 and carries the dust.
	id, err := applyBuyRound(guest2, gnot(1), "round two")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if id != 2 {
		t.Fatalf("expected round 2, got %d", id)
	}
	r := currentRound()
	if r == nil || r.Pot != gnot(1)+CupPrice/2 {
		t.Fatalf("expected pot 1.5 GNOT with carried dust, got %v", r)
	}
	// A claimer from round 1 may claim again in round 2.
	if _, err := applyClaim(guest); err != nil {
		t.Fatalf("round-1 claimer should be able to claim in round 2: %v", err)
	}
}

func TestHallOfFameOrdering(t *testing.T) {
	reset(t)
	applyBuyRound(guest, gnot(1), "")
	applyBuyRound(sponsor, gnot(4), "")
	if len(hallOrder) != 2 || hallOrder[0] != sponsor || hallOrder[1] != guest {
		t.Fatalf("hall order wrong: %v", hallOrder)
	}
	if GetSponsored(guest) != gnot(1) || GetSponsored(sponsor) != gnot(4) {
		t.Fatal("lifetime totals wrong")
	}
}

func TestFmtGNOT(t *testing.T) {
	cases := map[int64]string{
		0:       "0 GNOT",
		1000000: "1 GNOT",
		1500000: "1.5 GNOT",
		1234567: "1.234567 GNOT",
		2000500: "2.0005 GNOT",
	}
	for in, want := range cases {
		if got := fmtGNOT(in); got != want {
			t.Fatalf("fmtGNOT(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestRender(t *testing.T) {
	reset(t)
	front := Render("")
	if front == "" {
		t.Fatal("empty front page")
	}
	applyBuyRound(sponsor, gnot(2), "To the tavern!")
	front = Render("")
	found := false
	for _, sub := range []string{"Round #1", "To the tavern!", "Hall of Fame"} {
		if !contains(front, sub) {
			t.Fatalf("front page missing %q", sub)
		}
		found = true
	}
	_ = found
	if h := Render("history"); !contains(h, "Round #1") {
		t.Fatal("history page missing round 1")
	}
	if Render("bogus") == "" {
		t.Fatal("bogus path should still render an error page")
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
