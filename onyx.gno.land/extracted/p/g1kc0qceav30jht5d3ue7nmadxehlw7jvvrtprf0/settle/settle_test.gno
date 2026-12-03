package settle

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func applyPlan(t *testing.T, bal map[string]int64, plan []Transfer) {
	t.Helper()
	for _, tr := range plan {
		if tr.Amount <= 0 {
			t.Fatalf("non-positive transfer %v", tr)
		}
		bal[tr.From] += tr.Amount
		bal[tr.To] -= tr.Amount
	}
	for k, v := range bal {
		if v != 0 {
			t.Fatalf("%s left at %d", k, v)
		}
	}
}

func TestPlanSimple(t *testing.T) {
	bal := map[string]int64{"alice": 30, "bob": -10, "carol": -20}
	plan, err := Plan(bal)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(plan))
	uassert.Equal(t, "carol", plan[0].From)
	uassert.Equal(t, int64(20), plan[0].Amount)
	applyPlan(t, bal, plan)
}

func TestPlanPrefersExactMatches(t *testing.T) {
	// Pure greedy would send d1's 40 to c1 and end up with four transfers.
	// Pairing d1 with c2 (both 40) first gets it done in three.
	bal := map[string]int64{"c1": 60, "c2": 40, "d1": -40, "d2": -35, "d3": -25}
	plan, err := Plan(bal)
	uassert.NoError(t, err)
	uassert.Equal(t, "d1", plan[0].From)
	uassert.Equal(t, "c2", plan[0].To)
	uassert.Equal(t, 3, len(plan))
	applyPlan(t, bal, plan)
}

func TestPlanAtMostNMinusOne(t *testing.T) {
	bal := map[string]int64{"a": 17, "b": 23, "c": -5, "d": -11, "e": -13, "f": -9, "g": -2}
	plan, err := Plan(bal)
	uassert.NoError(t, err)
	if len(plan) > 6 {
		t.Fatalf("too many transfers: %d", len(plan))
	}
	applyPlan(t, bal, plan)
}

func TestPlanDeterministic(t *testing.T) {
	a := map[string]int64{"x": 10, "y": 10, "z": -10, "w": -10}
	b := map[string]int64{"w": -10, "z": -10, "y": 10, "x": 10}
	pa, _ := Plan(a)
	pb, _ := Plan(b)
	uassert.Equal(t, len(pa), len(pb))
	for i := range pa {
		uassert.Equal(t, pa[i].From, pb[i].From)
		uassert.Equal(t, pa[i].To, pb[i].To)
	}
}

func TestPlanEmptyAndErrors(t *testing.T) {
	plan, err := Plan(map[string]int64{"a": 0})
	uassert.NoError(t, err)
	uassert.Equal(t, 0, len(plan))

	_, err = Plan(map[string]int64{"a": 5, "b": -4})
	uassert.ErrorIs(t, err, ErrUnbalanced)
}

func TestSplit(t *testing.T) {
	parts, err := Split(100, []int64{1, 1, 1})
	uassert.NoError(t, err)
	uassert.Equal(t, int64(34), parts[0])
	uassert.Equal(t, int64(33), parts[1])
	uassert.Equal(t, int64(33), parts[2])

	// 2:1 split of 1000 with a remainder.
	parts, _ = Split(1001, []int64{2, 1})
	uassert.Equal(t, int64(667), parts[0])
	uassert.Equal(t, int64(334), parts[1])

	// The bigger fractional remainder wins the spare unit, not the first index.
	parts, _ = Split(10, []int64{1, 2})
	uassert.Equal(t, int64(3), parts[0])
	uassert.Equal(t, int64(7), parts[1])

	_, err = Split(10, []int64{1, 0})
	uassert.ErrorIs(t, err, ErrBadWeights)
	_, err = Split(10, nil)
	uassert.ErrorIs(t, err, ErrBadWeights)
}

func TestSplitAlwaysSums(t *testing.T) {
	weights := []int64{3, 7, 1, 1, 5}
	for total := int64(0); total < 200; total += 7 {
		parts, err := Split(total, weights)
		uassert.NoError(t, err)
		var s int64
		for _, p := range parts {
			s += p
		}
		uassert.Equal(t, total, s)
	}
}

func TestAmounts(t *testing.T) {
	cases := []struct {
		in   string
		dec  int
		want int64
	}{
		{"12.5", 2, 1250},
		{"12", 2, 1200},
		{".75", 2, 75},
		{"1,250.00", 2, 125000},
		{"3.141592", 6, 3141592},
		{"0", 0, 0},
	}
	for _, c := range cases {
		got, err := ParseAmount(c.in, c.dec)
		uassert.NoError(t, err, c.in)
		uassert.Equal(t, c.want, got, c.in)
	}
	for _, bad := range []string{"", "-1", "1.234", "abc", "1.2.3", "1e5", "9999999999999999"} {
		_, err := ParseAmount(bad, 2)
		uassert.ErrorIs(t, err, ErrBadAmount, bad)
	}

	uassert.Equal(t, "12.50", FormatAmount(1250, 2))
	uassert.Equal(t, "0.05", FormatAmount(5, 2))
	uassert.Equal(t, "-1,234,567.89", FormatAmount(-123456789, 2))
	uassert.Equal(t, "1.500000", FormatAmount(1500000, 6))
	uassert.Equal(t, "1,000", FormatAmount(1000, 0))
}
