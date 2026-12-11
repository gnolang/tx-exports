package brier

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestScore(t *testing.T) {
	cases := []struct {
		pct  int
		yes  bool
		want int
	}{
		{100, true, 0},
		{0, false, 0},
		{50, true, 2500},
		{50, false, 2500},
		{0, true, 10000},
		{100, false, 10000},
		{70, true, 900},
		{70, false, 4900},
		{1, false, 1},
		{99, false, 9801},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, Score(c.pct, c.yes))
	}
}

func TestScoreRejectsOutOfRange(t *testing.T) {
	panicsWith(t, "forecast must be between 0 and 100 percent", func() { Score(-1, true) })
	panicsWith(t, "forecast must be between 0 and 100 percent", func() { Score(101, false) })
	panicsWith(t, "forecast must be between 0 and 100 percent", func() { BucketOf(101) })
}

func TestBucketOf(t *testing.T) {
	uassert.Equal(t, 0, BucketOf(0))
	uassert.Equal(t, 0, BucketOf(9))
	uassert.Equal(t, 1, BucketOf(10))
	uassert.Equal(t, 5, BucketOf(55))
	uassert.Equal(t, 9, BucketOf(99))
	uassert.Equal(t, 9, BucketOf(100))
}

func TestEmptyRecord(t *testing.T) {
	var r Record
	uassert.Equal(t, -1, r.Mean())
	uassert.Equal(t, 0, r.Skill())
	uassert.Equal(t, -1, r.Buckets[3].AvgPct())
	uassert.Equal(t, -1, r.Buckets[3].YesPct())
}

func TestRecord(t *testing.T) {
	var r Record
	uassert.Equal(t, 900, r.Add(70, true))
	uassert.Equal(t, 400, r.Add(80, true))
	uassert.Equal(t, 4900, r.Add(70, false))
	uassert.Equal(t, 3, r.N)
	uassert.Equal(t, 6200, r.Sum)
	uassert.Equal(t, 2067, r.Mean()) // 6200/3 = 2066.67
	// 100 * (7500 - 6200) / 7500 = 17.33
	uassert.Equal(t, 17, r.Skill())

	b7 := r.Buckets[7]
	uassert.Equal(t, 2, b7.N)
	uassert.Equal(t, 1, b7.Yes)
	uassert.Equal(t, 70, b7.AvgPct())
	uassert.Equal(t, 50, b7.YesPct())
	b8 := r.Buckets[8]
	uassert.Equal(t, 1, b8.N)
	uassert.Equal(t, 100, b8.YesPct())
}

func TestSkillSigns(t *testing.T) {
	var perfect Record
	perfect.Add(100, true)
	perfect.Add(0, false)
	uassert.Equal(t, 100, perfect.Skill())
	uassert.Equal(t, 0, perfect.Mean())

	var flip Record
	flip.Add(50, true)
	flip.Add(50, false)
	uassert.Equal(t, 0, flip.Skill())

	var bad Record
	bad.Add(90, false) // 8100
	uassert.Equal(t, -224, bad.Skill())
}

func TestDivRound(t *testing.T) {
	uassert.Equal(t, 3, divRound(5, 2))
	uassert.Equal(t, 2, divRound(5, 3))
	uassert.Equal(t, -3, divRound(-5, 2))
	uassert.Equal(t, -2, divRound(-5, 3))
	uassert.Equal(t, 0, divRound(0, 7))
}

func panicsWith(t *testing.T, want string, f func()) {
	t.Helper()
	defer func() {
		r := recover()
		if r == nil {
			t.Errorf("expected a panic with %q", want)
			return
		}
		if s, ok := r.(string); !ok || s != want {
			t.Errorf("panic = %v, want %q", r, want)
		}
	}()
	f()
}
