package rosca

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func sum(xs []int64) int64 {
	var s int64
	for _, x := range xs {
		s += x
	}
	return s
}

func TestSplitEven(t *testing.T) {
	uassert.Equal(t, 0, len(SplitEven(10, 0)))

	s := SplitEven(10, 3)
	uassert.Equal(t, int64(4), s[0])
	uassert.Equal(t, int64(3), s[1])
	uassert.Equal(t, int64(3), s[2])
	uassert.Equal(t, int64(10), sum(s))

	s = SplitEven(2, 5)
	uassert.Equal(t, int64(2), sum(s))
	uassert.Equal(t, int64(0), s[4])

	s = SplitEven(-5, 2)
	uassert.Equal(t, int64(0), sum(s))

	// exact for every n up to 12, the largest circle the realm allows
	for n := 1; n <= 12; n++ {
		uassert.Equal(t, int64(1_000_003), sum(SplitEven(1_000_003, n)))
	}
}

func TestHighestBid(t *testing.T) {
	_, ok := HighestBid(nil)
	uassert.False(t, ok)

	best, ok := HighestBid([]Bid{
		{Member: 1, Discount: 50, Seq: 1},
		{Member: 2, Discount: 80, Seq: 2},
		{Member: 3, Discount: 80, Seq: 3},
		{Member: 4, Discount: 10, Seq: 4},
	})
	uassert.True(t, ok)
	uassert.Equal(t, 2, best.Member) // tie on 80 goes to the earlier bid

	best, _ = HighestBid([]Bid{{Member: 7, Discount: 0, Seq: 9}})
	uassert.Equal(t, 7, best.Member)
}

func TestMaxDiscount(t *testing.T) {
	uassert.Equal(t, int64(300), MaxDiscount(1000, 3000))
	uassert.Equal(t, int64(0), MaxDiscount(1000, 0))
	uassert.Equal(t, int64(1000), MaxDiscount(1000, 20000))
	uassert.Equal(t, int64(0), MaxDiscount(0, 3000))
	// large pots do not overflow
	uassert.Equal(t, int64(2_766_917_571_066_199_999), MaxDiscount(9_223_058_570_220_666_666, 3000))
	uassert.Equal(t, int64(3), MaxDiscount(11, 3000)) // 3.3 rounds down
}

func TestCover(t *testing.T) {
	from, short := Cover(100, 250)
	uassert.Equal(t, int64(100), from)
	uassert.Equal(t, int64(0), short)

	from, short = Cover(100, 40)
	uassert.Equal(t, int64(40), from)
	uassert.Equal(t, int64(60), short)

	from, short = Cover(100, 0)
	uassert.Equal(t, int64(0), from)
	uassert.Equal(t, int64(100), short)

	from, short = Cover(0, 50)
	uassert.Equal(t, int64(0), from)
	uassert.Equal(t, int64(0), short)
}

func TestPayout(t *testing.T) {
	p, s := Payout(600, 90)
	uassert.Equal(t, int64(510), p)
	uassert.Equal(t, int64(90), s)

	p, s = Payout(600, -1)
	uassert.Equal(t, int64(600), p)
	uassert.Equal(t, int64(0), s)

	p, s = Payout(600, 900)
	uassert.Equal(t, int64(0), p)
	uassert.Equal(t, int64(600), s)
}

func TestRounds(t *testing.T) {
	uassert.Equal(t, int64(1300), DueAt(1000, 100, 3))
	uassert.Equal(t, 0, OpenRound(1000, 100, 999, 5))
	uassert.Equal(t, 1, OpenRound(1000, 100, 1000, 5))
	uassert.Equal(t, 1, OpenRound(1000, 100, 1099, 5))
	uassert.Equal(t, 2, OpenRound(1000, 100, 1100, 5))
	uassert.Equal(t, 5, OpenRound(1000, 100, 1499, 5))
	uassert.Equal(t, 6, OpenRound(1000, 100, 1500, 5))
	uassert.Equal(t, 0, OpenRound(1000, 0, 2000, 5))
}

func TestDueAfter(t *testing.T) {
	// round 1 and rounds settled on time keep the fixed schedule
	uassert.Equal(t, int64(1060), DueAfter(1000, 60, 1, 0))
	uassert.Equal(t, int64(1120), DueAfter(1000, 60, 2, 1060))
	// an early settle does not pull the next round forward
	uassert.Equal(t, int64(1120), DueAfter(1000, 60, 2, 1010))
	// a late settle gives the next round a full period from then
	uassert.Equal(t, int64(1500), DueAfter(1000, 60, 2, 1440))
	// not settled yet: the schedule
	uassert.Equal(t, int64(1180), DueAfter(1000, 60, 3, 0))
}
