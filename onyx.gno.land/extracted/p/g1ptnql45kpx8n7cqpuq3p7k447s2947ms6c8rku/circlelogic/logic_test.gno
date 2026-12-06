package circlelogic

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestValidParams(t *testing.T) {
	ok, _ := ValidParams("Arisan RT 05", 5000000, 10, 168)
	uassert.True(t, ok)

	ok, _ = ValidParams("ab", 5000000, 10, 168)
	uassert.False(t, ok, "name too short")

	ok, _ = ValidParams("Valid Name", 999999, 10, 168)
	uassert.False(t, ok, "contribution below minimum")

	ok, _ = ValidParams("Valid Name", 5000000, 2, 168)
	uassert.False(t, ok, "too few members")

	ok, _ = ValidParams("Valid Name", 5000000, 21, 168)
	uassert.False(t, ok, "too many members")

	ok, _ = ValidParams("Valid Name", 5000000, 10, 0)
	uassert.False(t, ok, "round too short")

	ok, _ = ValidParams("Valid Name", 5000000, 10, 721)
	uassert.False(t, ok, "round too long")
}

func TestJoinCostAndPot(t *testing.T) {
	uassert.Equal(t, int64(10000000), JoinCost(5000000))
	uassert.Equal(t, int64(50000000), PotAmount(5000000, 10))
	uassert.Equal(t, int64(0), PotAmount(5000000, 0))
}

func TestRecipientIndex(t *testing.T) {
	uassert.Equal(t, 0, RecipientIndex(0, 4))
	uassert.Equal(t, 3, RecipientIndex(3, 4))
	uassert.Equal(t, 1, RecipientIndex(5, 4))
	uassert.Equal(t, 0, RecipientIndex(2, 0))
}

func TestPenaltyRoundsUp(t *testing.T) {
	uassert.Equal(t, int64(0), Penalty(0))
	uassert.Equal(t, int64(0), Penalty(-5))
	uassert.Equal(t, int64(500000), Penalty(5000000)) // exactly 10%
	uassert.Equal(t, int64(1), Penalty(1))            // 0.1 ugnot rounds up to 1
	uassert.Equal(t, int64(1000000), Penalty(9999999))
	uassert.Equal(t, int64(5500000), CatchUpDue(5000000))
}

func TestSplitEqual(t *testing.T) {
	per, rem := SplitEqual(100, 3)
	uassert.Equal(t, int64(33), per)
	uassert.Equal(t, int64(1), rem)

	per, rem = SplitEqual(99, 3)
	uassert.Equal(t, int64(33), per)
	uassert.Equal(t, int64(0), rem)

	per, rem = SplitEqual(100, 0)
	uassert.Equal(t, int64(0), per)
	uassert.Equal(t, int64(100), rem)
}

func TestFormatUgnot(t *testing.T) {
	uassert.Equal(t, "0 GNOT", FormatUgnot(0))
	uassert.Equal(t, "1 GNOT", FormatUgnot(1000000))
	uassert.Equal(t, "1.5 GNOT", FormatUgnot(1500000))
	uassert.Equal(t, "0.000001 GNOT", FormatUgnot(1))
	uassert.Equal(t, "12.25 GNOT", FormatUgnot(12250000))
	uassert.Equal(t, "1000000 GNOT", FormatUgnot(1000000000000))
	uassert.Equal(t, "-2.5 GNOT", FormatUgnot(-2500000))
}
