package bountymath

import (
	"math"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func assertPanicsMsg(t *testing.T, want string, fn func()) {
	t.Helper()
	var got any
	func() {
		defer func() {
			got = recover()
		}()
		fn()
	}()
	if got == nil {
		t.Fatalf("expected panic %q, but did not panic", want)
	}
	gotStr, ok := got.(string)
	if !ok {
		t.Fatalf("expected string panic %q, got non-string %v", want, got)
	}
	uassert.Equal(t, want, gotStr)
}

func TestMulDivBpsZeroAndFull(t *testing.T) {
	uassert.Equal(t, int64(0), MulDivBps(0, 5000))
	uassert.Equal(t, int64(0), MulDivBps(1_000_000, 0))
	uassert.Equal(t, int64(1_000_000), MulDivBps(1_000_000, 10000))
	uassert.Equal(t, int64(250_000), MulDivBps(1_000_000, 2500))
}

func TestMulDivBpsMaxInt64NoOverflow(t *testing.T) {
	full := MulDivBps(math.MaxInt64, 10000)
	uassert.Equal(t, int64(math.MaxInt64), full)

	half := MulDivBps(math.MaxInt64, 5000)
	uassert.Equal(t, int64(math.MaxInt64/2), half)

	almost := MulDivBps(math.MaxInt64, 9999)
	uassert.True(t, almost > 0 && almost < math.MaxInt64)
}

func TestMulDivBpsPanicsOnInvalidArgs(t *testing.T) {
	assertPanicsMsg(t, "bountymath: negative amount", func() {
		MulDivBps(-1, 5000)
	})
	assertPanicsMsg(t, "bountymath: bps out of range [0, 10000]", func() {
		MulDivBps(1000, -1)
	})
	assertPanicsMsg(t, "bountymath: bps out of range [0, 10000]", func() {
		MulDivBps(1000, 10001)
	})
}

func TestSplitBpsZeroDustPropertyMatrix(t *testing.T) {
	amounts := []int64{0, 1, 2, 3, 7, 13, 99, 999, 1000, 9999, 10001, 1_000_000, 3_333_333, 999_999_999_999, math.MaxInt64}
	contribSplits := []int64{0, 1, 3333, 5000, 6667, 7500, 9999, 10000}
	feeSplits := []int64{0, 1, 250, 500, 1000, 1999, 2000}

	for _, amt := range amounts {
		for _, cbps := range contribSplits {
			for _, fbps := range feeSplits {
				c, s, f := SplitBps(amt, cbps, fbps)
				uassert.True(t, c >= 0)
				uassert.True(t, s >= 0)
				uassert.True(t, f >= 0)
				uassert.Equal(t, amt, c+s+f)
			}
		}
	}
}

func TestSplitBpsExactConcreteScenarios(t *testing.T) {
	c, s, f := SplitBps(1_000_000, 7000, 500)
	uassert.Equal(t, int64(50_000), f)
	uassert.Equal(t, int64(665_000), c)
	uassert.Equal(t, int64(285_000), s)
	uassert.Equal(t, int64(1_000_000), c+s+f)

	c2, s2, f2 := SplitBps(2_500_000, 10000, 0)
	uassert.Equal(t, int64(2_500_000), c2)
	uassert.Equal(t, int64(0), s2)
	uassert.Equal(t, int64(0), f2)

	c3, s3, f3 := SplitBps(2_000_000, 0, 250)
	uassert.Equal(t, int64(0), c3)
	uassert.Equal(t, int64(1_950_000), s3)
	uassert.Equal(t, int64(50_000), f3)
}

func TestSplitBpsPrimeAmountDustConservation(t *testing.T) {
	c, s, f := SplitBps(997, 3333, 333)
	uassert.Equal(t, int64(33), f)
	uassert.Equal(t, int64(321), c)
	uassert.Equal(t, int64(643), s)
	uassert.Equal(t, int64(997), c+s+f)
}

func TestSplitBpsRejectsInvalidParams(t *testing.T) {
	uassert.True(t, ValidateSplitParams(-5, 5000, 500) != "")
	uassert.True(t, ValidateSplitParams(1000, -1, 500) != "")
	uassert.True(t, ValidateSplitParams(1000, 10001, 500) != "")
	uassert.True(t, ValidateSplitParams(1000, 5000, -1) != "")
	uassert.True(t, ValidateSplitParams(1000, 5000, 2001) != "")
	uassert.Equal(t, "", ValidateSplitParams(1000, 5000, 2000))

	assertPanicsMsg(t, "bountymath: arbiterFeeBps must be between 0 and 2000", func() {
		SplitBps(1000, 5000, 2500)
	})
}

func TestDistributeArbiterFeeZeroDust(t *testing.T) {
	shares := DistributeArbiterFee(100, 3)
	uassert.Equal(t, 3, len(shares))
	uassert.Equal(t, int64(34), shares[0])
	uassert.Equal(t, int64(33), shares[1])
	uassert.Equal(t, int64(33), shares[2])
	uassert.Equal(t, int64(100), shares[0]+shares[1]+shares[2])

	small := DistributeArbiterFee(2, 5)
	var sum int64
	for _, v := range small {
		sum += v
	}
	uassert.Equal(t, int64(2), sum)
	uassert.Equal(t, int64(1), small[0])
	uassert.Equal(t, int64(1), small[1])
	uassert.Equal(t, int64(0), small[2])
}

func TestDistributeArbiterFeeZeroPool(t *testing.T) {
	shares := DistributeArbiterFee(0, 4)
	uassert.Equal(t, 4, len(shares))
	for _, v := range shares {
		uassert.Equal(t, int64(0), v)
	}
}

func TestDistributeArbiterFeePanics(t *testing.T) {
	assertPanicsMsg(t, "bountymath: negative fee pool", func() {
		DistributeArbiterFee(-1, 2)
	})
	assertPanicsMsg(t, "bountymath: voters must be positive", func() {
		DistributeArbiterFee(100, 0)
	})
}

func TestValidateSHA256HexValid(t *testing.T) {
	h := "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
	uassert.True(t, ValidateSHA256Hex(h))
	allF := "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
	uassert.True(t, ValidateSHA256Hex(allF))
}

func TestValidateSHA256HexRejectsMalformedAndZero(t *testing.T) {
	uassert.False(t, ValidateSHA256Hex("2cf24dba5fb0a30e"))
	uassert.False(t, ValidateSHA256Hex("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b98240"))
	uassert.False(t, ValidateSHA256Hex("0x2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b98"))
	uassert.False(t, ValidateSHA256Hex("2CF24DBA5FB0A30E26E83B2AC5B9E29E1B161E5C1FA7425E73043362938B9824"))
	uassert.False(t, ValidateSHA256Hex("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b982g"))
	uassert.False(t, ValidateSHA256Hex(" 2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b982"))
	uassert.False(t, ValidateSHA256Hex("0000000000000000000000000000000000000000000000000000000000000000"))
	uassert.False(t, ValidateSHA256Hex(""))
}

func TestParseMilestoneAmountsValid(t *testing.T) {
	amts, total, errMsg := ParseMilestoneAmounts("500000, 1000000, 500000")
	uassert.Equal(t, "", errMsg)
	uassert.Equal(t, 3, len(amts))
	uassert.Equal(t, int64(500_000), amts[0])
	uassert.Equal(t, int64(1_000_000), amts[1])
	uassert.Equal(t, int64(500_000), amts[2])
	uassert.Equal(t, int64(2_000_000), total)
}

func TestParseMilestoneAmountsMaxBoundary(t *testing.T) {
	// Exactly 16 milestones is valid.
	amts, total, errMsg := ParseMilestoneAmounts("1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16")
	uassert.Equal(t, "", errMsg)
	uassert.Equal(t, 16, len(amts))
	uassert.Equal(t, int64(136), total)
}

func TestParseMilestoneAmountsErrors(t *testing.T) {
	_, _, e1 := ParseMilestoneAmounts("")
	uassert.True(t, e1 != "")

	_, _, e2 := ParseMilestoneAmounts("1000,0,2000")
	uassert.True(t, e2 != "")

	_, _, e3 := ParseMilestoneAmounts("1000,-500")
	uassert.True(t, e3 != "")

	_, _, e4 := ParseMilestoneAmounts("1000,,2000")
	uassert.True(t, e4 != "")

	_, _, e5 := ParseMilestoneAmounts("1000,abc")
	uassert.True(t, e5 != "")

	_, _, e6 := ParseMilestoneAmounts("1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1")
	uassert.True(t, e6 != "")

	_, _, e7 := ParseMilestoneAmounts("9223372036854775807,1")
	uassert.True(t, e7 != "")
}

func TestValidateArbiterConfigBounds(t *testing.T) {
	uassert.Equal(t, "", ValidateArbiterConfig(1, 1, 0))
	uassert.Equal(t, "", ValidateArbiterConfig(3, 2, 500))
	uassert.Equal(t, "", ValidateArbiterConfig(9, 5, 2000))

	uassert.True(t, ValidateArbiterConfig(0, 1, 500) != "")
	uassert.True(t, ValidateArbiterConfig(10, 5, 500) != "")
	uassert.True(t, ValidateArbiterConfig(3, 0, 500) != "")
	uassert.True(t, ValidateArbiterConfig(3, 4, 500) != "")
	uassert.True(t, ValidateArbiterConfig(3, 2, -1) != "")
	uassert.True(t, ValidateArbiterConfig(3, 2, 2001) != "")
}

func TestResolveArbiterVotesBelowQuorum(t *testing.T) {
	bps, reached := ResolveArbiterVotes([]int64{8000}, 2)
	uassert.False(t, reached)
	uassert.Equal(t, int64(0), bps)

	bps0, reached0 := ResolveArbiterVotes(nil, 1)
	uassert.False(t, reached0)
	uassert.Equal(t, int64(0), bps0)
}

func TestResolveArbiterVotesSingleArbiter(t *testing.T) {
	bps, reached := ResolveArbiterVotes([]int64{4250}, 1)
	uassert.True(t, reached)
	uassert.Equal(t, int64(4250), bps)
}

func TestResolveArbiterVotesOddMedianAndOutlierResistance(t *testing.T) {
	votes := []int64{8000, 0, 7500}
	bps, reached := ResolveArbiterVotes(votes, 3)
	uassert.True(t, reached)
	uassert.Equal(t, int64(7500), bps)
	uassert.Equal(t, int64(8000), votes[0])
	uassert.Equal(t, int64(0), votes[1])
}

func TestResolveArbiterVotesEvenTieMidpoint(t *testing.T) {
	bps, reached := ResolveArbiterVotes([]int64{10000, 4000}, 2)
	uassert.True(t, reached)
	uassert.Equal(t, int64(7000), bps)

	bps4, reached4 := ResolveArbiterVotes([]int64{10000, 1000, 8000, 6000}, 4)
	uassert.True(t, reached4)
	uassert.Equal(t, int64(7000), bps4)
}

func TestResolveArbiterVotesSupermajorityAgreement(t *testing.T) {
	bps, reached := ResolveArbiterVotes([]int64{0, 6000, 6000, 10000, 6000}, 5)
	uassert.True(t, reached)
	uassert.Equal(t, int64(6000), bps)
}

func TestResolveArbiterVotesPanicsOnInvalid(t *testing.T) {
	assertPanicsMsg(t, "bountymath: threshold must be positive", func() {
		ResolveArbiterVotes([]int64{5000}, 0)
	})
	assertPanicsMsg(t, "bountymath: vote bps out of range [0, 10000]", func() {
		ResolveArbiterVotes([]int64{5000, 10001}, 2)
	})
	assertPanicsMsg(t, "bountymath: vote bps out of range [0, 10000]", func() {
		ResolveArbiterVotes([]int64{-5}, 1)
	})
}

func TestCanTransitionBountyFSM(t *testing.T) {
	uassert.True(t, CanTransitionBounty(BountyOpen, BountyClaimed))
	uassert.True(t, CanTransitionBounty(BountyOpen, BountyExpired))
	uassert.False(t, CanTransitionBounty(BountyOpen, BountySettled))

	uassert.True(t, CanTransitionBounty(BountyClaimed, BountySettled))
	uassert.True(t, CanTransitionBounty(BountyClaimed, BountyExpired))
	uassert.False(t, CanTransitionBounty(BountyClaimed, BountyOpen))

	uassert.False(t, CanTransitionBounty(BountySettled, BountyExpired))
	uassert.False(t, CanTransitionBounty(BountyExpired, BountyClaimed))
}

func TestCanTransitionMilestoneFSM(t *testing.T) {
	uassert.True(t, CanTransitionMilestone(MilestonePending, MilestoneSubmitted))
	uassert.True(t, CanTransitionMilestone(MilestonePending, MilestoneClawedBack))
	uassert.False(t, CanTransitionMilestone(MilestonePending, MilestoneApproved))
	uassert.False(t, CanTransitionMilestone(MilestonePending, MilestoneDisputed))

	uassert.True(t, CanTransitionMilestone(MilestoneSubmitted, MilestoneApproved))
	uassert.True(t, CanTransitionMilestone(MilestoneSubmitted, MilestoneDisputed))
	uassert.True(t, CanTransitionMilestone(MilestoneSubmitted, MilestoneClawedBack))
	uassert.False(t, CanTransitionMilestone(MilestoneSubmitted, MilestoneResolved))

	uassert.True(t, CanTransitionMilestone(MilestoneDisputed, MilestoneResolved))
	uassert.False(t, CanTransitionMilestone(MilestoneDisputed, MilestoneClawedBack))

	uassert.False(t, CanTransitionMilestone(MilestoneApproved, MilestoneDisputed))
	uassert.False(t, CanTransitionMilestone(MilestoneResolved, MilestoneApproved))
	uassert.False(t, CanTransitionMilestone(MilestoneClawedBack, MilestoneSubmitted))
}

func TestCanClawbackMilestoneGuards(t *testing.T) {
	deadline := int64(1_800_001_000)
	uassert.False(t, CanClawbackMilestone(deadline-1, deadline, MilestonePending))
	uassert.True(t, CanClawbackMilestone(deadline, deadline, MilestonePending))
	uassert.True(t, CanClawbackMilestone(deadline+10, deadline, MilestoneSubmitted))
	uassert.False(t, CanClawbackMilestone(deadline+10, deadline, MilestoneDisputed))
	uassert.False(t, CanClawbackMilestone(deadline+10, deadline, MilestoneApproved))
	uassert.False(t, CanClawbackMilestone(deadline+10, deadline, MilestoneResolved))
	uassert.False(t, CanClawbackMilestone(deadline+10, deadline, MilestoneClawedBack))
}

func TestFormatUgnotPrecision(t *testing.T) {
	uassert.Equal(t, "0.000000 GNOT", FormatUgnot(0))
	uassert.Equal(t, "0.000001 GNOT", FormatUgnot(1))
	uassert.Equal(t, "1.500000 GNOT", FormatUgnot(1_500_000))
	uassert.Equal(t, "12.045000 GNOT", FormatUgnot(12_045_000))
	uassert.Equal(t, "-0.250000 GNOT", FormatUgnot(-250_000))
}
