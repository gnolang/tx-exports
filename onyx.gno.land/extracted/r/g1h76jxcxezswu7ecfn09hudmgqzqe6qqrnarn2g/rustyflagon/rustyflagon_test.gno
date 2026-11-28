package rustyflagon

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

var (
	testGuest  = address("g1guest00000000000000000000000000000000000")
	testTipper = address("g1tipper0000000000000000000000000000000000")
)

func resetState() {
	guests = nil
	tips = nil
	totalTips = 0
	tipTotals = map[address]int64{}
	leaderAddr = [leaderboardN]address{}
	leaderAmt = [leaderboardN]int64{}
}

func TestSign(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(testGuest))

	n := Sign(cross(cur), "Bima", "Great ale, will return!")
	if n != 1 {
		t.Fatalf("Sign() = %d, want 1", n)
	}
	if GuestCount() != 1 {
		t.Fatalf("GuestCount() = %d, want 1", GuestCount())
	}
	out := Render("")
	if !strings.Contains(out, "Bima") || !strings.Contains(out, "Great ale") {
		t.Fatalf("Render missing guest entry:\n%s", out)
	}
}

func TestCleanSignInputRejectsEmptyName(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("cleanSignInput with empty name should panic")
		}
	}()
	cleanSignInput("   ", "hello")
}

func TestTipForwardsToKeeper(cur realm, t *testing.T) {
	resetState()
	realmAddr := RealmAddress()
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: Denom, Amount: 2_500_000}})
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 2_500_000}})
	testing.SetRealm(testing.NewUserRealm(testTipper))

	got := Tip(cross(cur), "for the house")
	if got != 2_500_000 {
		t.Fatalf("Tip() = %d, want 2500000", got)
	}

	b := banker.NewReadonlyBanker()
	if bal := b.GetCoin(Keeper, Denom); bal != 2_500_000 {
		t.Fatalf("keeper balance = %d, want 2500000", bal)
	}
	if bal := b.GetCoin(realmAddr, Denom); bal != 0 {
		t.Fatalf("realm balance = %d, want 0 (tips are forwarded)", bal)
	}
	if TotalTips() != 2_500_000 || TipCount() != 1 {
		t.Fatalf("totals wrong: total=%d count=%d", TotalTips(), TipCount())
	}
	if TippedBy(testTipper) != 2_500_000 {
		t.Fatalf("TippedBy = %d, want 2500000", TippedBy(testTipper))
	}
	if leaderAddr[0] != testTipper || leaderAmt[0] != 2_500_000 {
		t.Fatalf("leaderboard wrong: %v %d", leaderAddr[0], leaderAmt[0])
	}
}

func TestTipAmountRejectsEmptyEnvelope(t *testing.T) {
	defer func() {
		if recover() == nil {
			t.Fatalf("tipAmount without coins should panic")
		}
	}()
	tipAmount(chain.Coins{})
}

func TestTipAmountAcceptsUgnot(t *testing.T) {
	got := tipAmount(chain.Coins{{Denom: Denom, Amount: 42}})
	if got != 42 {
		t.Fatalf("tipAmount = %d, want 42", got)
	}
}

func TestRenderEscapesUserInput(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(testGuest))
	Sign(cross(cur), "**bold** [link](http://evil.example)", "<script>alert(1)</script>")
	out := Render("")
	if strings.Contains(out, "**bold**") {
		t.Fatalf("Render did not escape markdown in name:\n%s", out)
	}
	if strings.Contains(out, "<script>") {
		t.Fatalf("Render did not escape HTML in message:\n%s", out)
	}
}

func TestFormatGNOT(t *testing.T) {
	cases := []struct {
		in   int64
		want string
	}{
		{0, "0"},
		{1_000_000, "1"},
		{2_500_000, "2.5"},
		{1, "0.000001"},
		{1_234_567, "1.234567"},
		{10_000_000, "10"},
	}
	for _, c := range cases {
		if got := formatGNOT(c.in); got != c.want {
			t.Fatalf("formatGNOT(%d) = %q, want %q", c.in, got, c.want)
		}
	}
}
