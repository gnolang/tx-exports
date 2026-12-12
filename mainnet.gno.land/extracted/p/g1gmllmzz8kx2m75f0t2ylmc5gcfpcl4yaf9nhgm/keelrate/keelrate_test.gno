package keelrate

import (
	"strings"
	"testing"
)

func mustPanic(t *testing.T, want string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Fatalf("expected panic %q", want)
		}
		if s, ok := r.(string); ok && !strings.Contains(s, want) {
			t.Fatalf("panic %q, want %q", s, want)
		}
	}()
	f()
}

func TestMulDiv(t *testing.T) {
	if MulDiv(10, 3, 4, false) != 7 || MulDiv(10, 3, 4, true) != 8 {
		t.Fatal("rounding")
	}
	if MulDiv(12, 3, 4, true) != 9 {
		t.Fatal("exact division must not round up")
	}
	// 128-bit intermediate: (2^62 * 1000) / 1000 fits
	big := int64(1) << 62
	if MulDiv(big, 1000, 1000, false) != big {
		t.Fatal("128-bit intermediate")
	}
	mustPanic(t, "overflow", func() { MulDiv(big, 4, 1, false) })
	mustPanic(t, "needs", func() { MulDiv(-1, 1, 1, false) })
	mustPanic(t, "needs", func() { MulDiv(1, 1, 0, false) })
}

func TestShareMathEmptyVault(t *testing.T) {
	// first deposit of 100 units into an empty vault: 100 * 1000 / 1
	s := ToShares(100, 0, 0, false)
	if s != 100_000 {
		t.Fatalf("first deposit shares %d", s)
	}
	// redeeming them returns (at most) what was paid
	a := ToAssets(s, 100, s, false)
	if a > 100 || a < 99 {
		t.Fatalf("round trip %d", a)
	}
}

func TestShareRoundingFavoursVault(t *testing.T) {
	ta, ts := int64(1_000_003), int64(999_000_017)
	for _, amt := range []int64{1, 7, 999, 123_457} {
		sh := ToShares(amt, ta, ts, false)
		back := ToAssets(sh, ta+amt, ts+sh, false)
		if back > amt {
			t.Fatalf("deposit %d then redeem got %d > paid", amt, back)
		}
	}
}

func TestInflationAttackDefeated(t *testing.T) {
	// attacker deposits 1 unit, then donates 10_000 units to the vault.
	// In a naive vault the victim's 9_999 deposit would round to 0 shares.
	attackerShares := ToShares(1, 0, 0, false) // 1000 shares
	ta := int64(1 + 10_000)
	ts := attackerShares
	victim := ToShares(9_999, ta, ts, false)
	if victim == 0 {
		t.Fatal("victim got zero shares")
	}
	// the attacker cannot profit: what it can redeem is < 1 + 10_000 donated
	ta2, ts2 := ta+9_999, ts+victim
	att := ToAssets(attackerShares, ta2, ts2, false)
	if att >= 1+10_000 {
		t.Fatalf("attacker profited: %d", att)
	}
	vic := ToAssets(victim, ta2, ts2, false)
	if vic < 9_999*90/100 {
		t.Fatalf("victim lost >10%%: %d", vic)
	}
}

func TestScoreNewAgent(t *testing.T) {
	p := Params{AgeFull: 1000, RefExposure: 1000}
	b := Score(Track{Collateral: 500}, p)
	// perf 17, dd 20, exp 0, coll 15 (50% of ref), bonus 0
	if b.Performance != 17 || b.Drawdown != 20 || b.Experience != 0 || b.Collateral != 15 || b.Total != 52 {
		t.Fatalf("new agent breakdown %+v", b)
	}
	if b.Grade != "BB" || !b.Probation || b.Tier != TierB {
		t.Fatalf("new agent should be BB on probation at tier B: %+v", b)
	}
}

func TestScoreVeteranAndPenalties(t *testing.T) {
	p := Params{AgeFull: 1000, RefExposure: 1000}
	tr := Track{Cycles: 12, Deployed: 100_000, PnL: 8_000, MaxDDBps: 300, AgeBlocks: 5000, Collateral: 5000, Outstanding: 0}
	b := Score(tr, p)
	// ret 800 bps -> (1800*35/2000)=31; dd 20-2=18; exp 15+5=20; coll 15; bonus 10
	if b.Performance != 31 || b.Drawdown != 18 || b.Experience != 20 || b.Collateral != 15 || b.Bonus != 10 || b.Total != 94 {
		t.Fatalf("veteran %+v", b)
	}
	if b.Grade != "AAA" || b.Probation {
		t.Fatalf("veteran grade %+v", b)
	}
	tr.Late = 2
	b = Score(tr, p)
	if b.Bonus != 0 || b.Penalty != 16 || b.Total != 94-10-16 {
		t.Fatalf("late %+v", b)
	}
	tr.Defaults = 1
	b = Score(tr, p)
	if b.Total != DefaultCeiling || b.Grade != "C" {
		t.Fatalf("default ceiling %+v", b)
	}
	// losses push performance down, deep drawdown zeroes that component
	b = Score(Track{Cycles: 5, Deployed: 10_000, PnL: -2_000, MaxDDBps: 4000, Collateral: 0}, p)
	if b.Performance != 0 || b.Drawdown != 0 || b.Collateral != 0 {
		t.Fatalf("loser %+v", b)
	}
}

func TestTiersAndCaps(t *testing.T) {
	cases := []struct {
		s    int
		want string
	}{{100, "AAA"}, {85, "AAA"}, {84, "AA"}, {65, "A"}, {55, "BBB"}, {45, "BB"}, {35, "B"}, {34, "C"}, {0, "C"}}
	for _, c := range cases {
		if Grades[TierOf(c.s)] != c.want {
			t.Fatalf("score %d -> %s want %s", c.s, Grades[TierOf(c.s)], c.want)
		}
	}
	// vault-bound: AAA 25% of 1M = 250k < 10x 100k
	if AllocationCap(TierAAA, 1_000_000, 100_000) != 250_000 {
		t.Fatal("vault bound")
	}
	// collateral-bound: B 2x 1000 = 2000 < 3% of 1M
	if AllocationCap(TierB, 1_000_000, 1000) != 2000 {
		t.Fatal("collateral bound")
	}
	if AllocationCap(TierC, 1_000_000, 1_000_000) != 0 || AllocationCap(TierA, 1_000_000, 0) != 0 {
		t.Fatal("C or no collateral gets nothing")
	}
	// caps are monotonic in tier
	for i := 1; i <= TierC; i++ {
		if AllocationCap(i, 1_000_000, 50_000) > AllocationCap(i-1, 1_000_000, 50_000) {
			t.Fatal("cap not monotonic")
		}
	}
}

func TestApplyCycleDrawdown(t *testing.T) {
	eq, pk, dd := EquityBase, EquityBase, int64(0)
	eq, pk, dd = ApplyCycle(eq, pk, dd, 1000, 100) // +10%
	if eq != 1_100_000 || pk != 1_100_000 || dd != 0 {
		t.Fatalf("gain %d %d %d", eq, pk, dd)
	}
	eq, pk, dd = ApplyCycle(eq, pk, dd, 1000, -200) // -20%
	if eq != 880_000 || pk != 1_100_000 || dd != 2000 {
		t.Fatalf("loss %d %d %d", eq, pk, dd)
	}
	eq, pk, dd = ApplyCycle(eq, pk, dd, 1000, -5000) // wiped out
	if eq != 0 || dd != BPS {
		t.Fatalf("wipe %d %d", eq, dd)
	}
}

func TestSplitAndWaterfall(t *testing.T) {
	pr, fee, v := SplitProfit(1000, 1500, 1000, true)
	if pr != 150 || fee != 100 || v != 750 {
		t.Fatal("split")
	}
	pr, fee, v = SplitProfit(1000, 1500, 1000, false)
	if pr != 0 || fee != 100 || v != 900 {
		t.Fatal("split without underwriters")
	}
	c, u, l := Waterfall(1000, 300, 500, true)
	if c != 300 || u != 500 || l != 200 {
		t.Fatalf("waterfall %d %d %d", c, u, l)
	}
	c, u, l = Waterfall(1000, 300, 500, false)
	if c != 300 || u != 0 || l != 700 {
		t.Fatal("waterfall no cover")
	}
	c, u, l = Waterfall(100, 300, 500, true)
	if c != 100 || u != 0 || l != 0 {
		t.Fatal("collateral covers all")
	}
}
