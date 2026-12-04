package oathmath

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestComputeSplitZeroDustInvariant(t *testing.T) {
	cases := []struct {
		rem int64
		bps int64
		c   int64
		b   int64
	}{
		{0, 5000, 0, 0},
		{1_000_000, 0, 0, 1_000_000},
		{1_000_000, 10_000, 1_000_000, 0},
		{1_000_000, 7_000, 700_000, 300_000},
		{1_000_001, 3_333, 333_300, 666_701},
		{999_999_999_999_999, 6_667, 666_699_999_999_999, 333_300_000_000_000},
	}

	for _, tc := range cases {
		toContractor, toBuyer, err := ComputeSplit(tc.rem, tc.bps)
		uassert.NoError(t, err)
		uassert.Equal(t, tc.c, toContractor)
		uassert.Equal(t, tc.b, toBuyer)
		uassert.Equal(t, tc.rem, toContractor+toBuyer)
	}

	_, _, err := ComputeSplit(-1, 5000)
	uassert.Error(t, err)
	_, _, err = ComputeSplit(1000, -1)
	uassert.Error(t, err)
	_, _, err = ComputeSplit(1000, 10_001)
	uassert.Error(t, err)
}

func TestParseMilestoneSpecs(t *testing.T) {
	specs, total, err := ParseMilestoneSpecs("Phase 1: Spec:1500000 | Core Realm:2500000 | Tests:1000000")
	uassert.NoError(t, err)
	uassert.Equal(t, 3, len(specs))
	uassert.Equal(t, int64(5_000_000), total)
	uassert.Equal(t, "Phase 1: Spec", specs[0].Title)
	uassert.Equal(t, int64(1_500_000), specs[0].Amount)

	_, _, err = ParseMilestoneSpecs("")
	uassert.Error(t, err)
	_, _, err = ParseMilestoneSpecs("BadFormatNoColon")
	uassert.Error(t, err)
	_, _, err = ParseMilestoneSpecs("Zero:0")
	uassert.Error(t, err)
	_, _, err = ParseMilestoneSpecs("A:1|B:1|C:1|D:1|E:1|F:1|G:1")
	uassert.Error(t, err)
}

func TestValidateSHA256AndFormatters(t *testing.T) {
	uassert.True(t, ValidateSHA256(""))
	uassert.True(t, ValidateSHA256("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
	uassert.False(t, ValidateSHA256("short"))
	uassert.False(t, ValidateSHA256("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"))

	uassert.Equal(t, "0.000000 GNOT", FormatGNOT(0))
	uassert.Equal(t, "1.500000 GNOT", FormatGNOT(1_500_000))
	uassert.Equal(t, "0.000042 GNOT", FormatGNOT(42))
	uassert.Equal(t, "[#####-----] 50%", ProgressBar(500, 1000))
	uassert.Equal(t, "[##########] 100%", ProgressBar(1000, 1000))
	uassert.Equal(t, `a\"b\\c\nd`, EscapeJSON("a\"b\\c\nd"))
}

