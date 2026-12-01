package proofly3

import (
	"chain"
	"testing"
)

func mustPanic(t *testing.T, name string, f func()) {
	t.Helper()
	defer func() {
		if r := recover(); r == nil {
			t.Fatalf("%s: expected panic, got none", name)
		}
	}()
	f()
}

func testCoins(amount int64) chain.Coins {
	if amount == 0 {
		return chain.Coins{}
	}
	return chain.Coins{{"ugnot", amount}}
}

func TestDepositCore(t *testing.T) {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)

	// Happy path: 10 pool + 1 fee + 1 gas = 12 GNOT sent.
	depositCore("g1creator000000000000000000000000000000000", "test-c1", 10_000_000, 1_000_000, 1_000_000, 2, 1765000000, testCoins(12_000_000))
	c := campaigns["test-c1"]
	if c.Pool != 10_000_000 || c.GasBudget != 1_000_000 || c.WinnerCount != 2 {
		t.Fatalf("bad stored campaign: %+v", c)
	}
	// Duplicate id panics.
	mustPanic(t, "duplicate deposit", func() {
		depositCore("g1creator000000000000000000000000000000000", "test-c1", 1, 0, 0, 1, 1765000000, testCoins(1))
	})
	// Wrong total panics.
	mustPanic(t, "wrong total", func() {
		depositCore("g1creator000000000000000000000000000000000", "test-c2", 10_000_000, 1_000_000, 1_000_000, 1, 1765000000, testCoins(11_000_000))
	})
	// Bad id panics (slash would break Render paths).
	mustPanic(t, "bad id", func() {
		depositCore("g1creator000000000000000000000000000000000", "a/b", 1, 0, 0, 1, 1765000000, testCoins(1))
	})
	// Zero winners panics.
	mustPanic(t, "zero winners", func() {
		depositCore("g1creator000000000000000000000000000000000", "test-c3", 1, 0, 0, 0, 1765000000, testCoins(1))
	})
}

func TestJoinDrawClaim(t *testing.T) {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)
	gasRebateUGNOT = 50_000

	creator := "g1creator000000000000000000000000000000000"
	alice := "g1alice00000000000000000000000000000000000"
	bob := "g1bob0000000000000000000000000000000000000"
	carol := "g1carol00000000000000000000000000000000000"

	depositCore(creator, "test-c1", 10_000_000, 1_000_000, 1_000_000, 2, 1000, testCoins(12_000_000))

	// Join with exact 1 GNOT fee, rebate comes from the gas budget.
	waived, rebate := joinCore("test-c1", alice, testCoins(1_000_000))
	if waived || rebate != 50_000 {
		t.Fatalf("alice join: waived=%v rebate=%d", waived, rebate)
	}
	if campaigns["test-c1"].GasBudget != 950_000 {
		t.Fatalf("gas budget after alice: %d", campaigns["test-c1"].GasBudget)
	}
	// Second join from the same wallet fails.
	mustPanic(t, "double join", func() {
		joinCore("test-c1", alice, testCoins(1_000_000))
	})
	// Wrong fee fails.
	mustPanic(t, "wrong fee", func() {
		joinCore("test-c1", bob, testCoins(500_000))
	})
	joinCore("test-c1", bob, testCoins(1_000_000))
	joinCore("test-c1", carol, testCoins(1_000_000))

	// Draw too early fails.
	mustPanic(t, "early draw", func() {
		drawCore("test-c1", creator, 100, 999)
	})
	// Draw by a stranger fails.
	mustPanic(t, "stranger draw", func() {
		drawCore("test-c1", alice, 100, 1000)
	})
	// Draw at end time works, picks exactly 2 distinct winners.
	winners := drawCore("test-c1", creator, 12345, 1000)
	if len(winners) != 2 {
		t.Fatalf("winners: %v", winners)
	}
	if winners[0] == winners[1] {
		t.Fatalf("duplicate winner: %v", winners)
	}
	// Same seed + same list is deterministic.
	again := pickWinners([]string{alice, bob, carol}, 2, 12345, 1000)
	if again[0] != winners[0] || again[1] != winners[1] {
		t.Fatalf("draw not deterministic: %v vs %v", winners, again)
	}
	// Second draw fails.
	mustPanic(t, "double draw", func() {
		drawCore("test-c1", creator, 12346, 1001)
	})

	// A non-winner cannot claim.
	loser := alice
	for _, w := range winners {
		if w == alice {
			loser = "g1nobody000000000000000000000000000000000"
		}
	}
	_ = loser
	nonWinner := ""
	for _, c := range []string{alice, bob, carol} {
		found := false
		for _, w := range winners {
			if w == c {
				found = true
			}
		}
		if !found {
			nonWinner = c
		}
	}
	mustPanic(t, "non-winner claim", func() {
		claimCore("test-c1", nonWinner, 1001)
	})
	// Winner claims 5 GNOT (10 / 2).
	payout := claimCore("test-c1", winners[0], 1001)
	if payout != 5_000_000 {
		t.Fatalf("payout: %d", payout)
	}
	// Second claim fails.
	mustPanic(t, "double claim", func() {
		claimCore("test-c1", winners[0], 1002)
	})
	// Claim after the 14-day window fails.
	mustPanic(t, "late claim", func() {
		claimCore("test-c1", winners[1], 1000+claimWindowSecs+1)
	})
	// But inside the window it works.
	if p := claimCore("test-c1", winners[1], 1000+claimWindowSecs); p != 5_000_000 {
		t.Fatalf("late-window payout: %d", p)
	}
}

func TestStakedJoinIsFree(t *testing.T) {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)
	gasRebateUGNOT = 50_000

	creator := "g1creator000000000000000000000000000000000"
	dave := "g1dave000000000000000000000000000000000000"
	depositCore(creator, "test-c1", 10_000_000, 1_000_000, 1_000_000, 1, 1000, testCoins(12_000_000))

	// Unstaked wallet must pay.
	mustPanic(t, "unstaked free join", func() {
		joinCore("test-c1", dave, testCoins(0))
	})
	// Stake 500, then join with 0 fee.
	stakeCore(dave, testCoins(500_000_000), 500)
	waived, rebate := joinCore("test-c1", dave, testCoins(0))
	if !waived || rebate != 50_000 {
		t.Fatalf("staked join: waived=%v rebate=%d", waived, rebate)
	}
}

func TestStakeUnstake(t *testing.T) {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)

	erin := "g1erin000000000000000000000000000000000000"
	// Any positive amount stakes; the 500 GNOT minimum is an app rule.
	mustPanic(t, "zero stake", func() {
		stakeCore(erin, testCoins(0), 1000)
	})
	total := stakeCore(erin, testCoins(100_000_000), 1000)
	if total != 100_000_000 {
		t.Fatalf("stake total: %d", total)
	}
	// Top-up adds, keeps the original stake time.
	total = stakeCore(erin, testCoins(400_000_000), 2000)
	if total != 500_000_000 || stakes[erin].StakedAt != 1000 {
		t.Fatalf("top-up: total=%d stakedAt=%d", total, stakes[erin].StakedAt)
	}
	// Early unstake with fee 0 fails.
	mustPanic(t, "early free unstake", func() {
		unstakeCore(erin, 0, 2000)
	})
	// Early unstake with a fee above the cap fails.
	mustPanic(t, "fee over cap", func() {
		unstakeCore(erin, 200_000_001, 2000)
	})
	// Early unstake with the $3 fee (~65 GNOT) returns the rest.
	refund, fee := unstakeCore(erin, 65_000_000, 2000)
	if refund != 435_000_000 || fee != 65_000_000 {
		t.Fatalf("early unstake: refund=%d fee=%d", refund, fee)
	}
	if _, ok := stakes[erin]; ok {
		t.Fatalf("stake not cleared")
	}
	// Unstake with no stake fails.
	mustPanic(t, "unstake without stake", func() {
		unstakeCore(erin, 0, 3000)
	})
	// After 7 days the fee must be 0, and a fee fails.
	stakeCore(erin, testCoins(500_000_000), 1000)
	mustPanic(t, "late unstake with fee", func() {
		unstakeCore(erin, 1, 1000+earlyUnstakeSecs)
	})
	refund, fee = unstakeCore(erin, 0, 1000+earlyUnstakeSecs)
	if refund != 500_000_000 || fee != 0 {
		t.Fatalf("late unstake: refund=%d fee=%d", refund, fee)
	}
}

func TestGasBudgetRunsOut(t *testing.T) {
	campaigns = make(map[string]*campaign)
	entries = make(map[string]map[string]bool)
	entryOrder = make(map[string][]string)
	stakes = make(map[string]*stakeRec)
	gasRebateUGNOT = 600_000

	creator := "g1creator000000000000000000000000000000000"
	depositCore(creator, "test-c1", 10_000_000, 1_000_000, 1_000_000, 1, 1000, testCoins(12_000_000))
	// Budget 1,000,000 covers one 600,000 rebate, not two.
	_, r1 := joinCore("test-c1", "g1one000000000000000000000000000000000000", testCoins(1_000_000))
	_, r2 := joinCore("test-c1", "g1two000000000000000000000000000000000000", testCoins(1_000_000))
	if r1 != 600_000 || r2 != 0 {
		t.Fatalf("rebates: %d %d", r1, r2)
	}
	// Join still succeeds when the budget is gone (proofer pays own gas).
	if campaigns["test-c1"].GasBudget != 400_000 {
		t.Fatalf("budget left: %d", campaigns["test-c1"].GasBudget)
	}
}
