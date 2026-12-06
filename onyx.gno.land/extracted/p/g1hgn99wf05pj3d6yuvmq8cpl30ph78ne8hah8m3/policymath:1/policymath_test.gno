package policymath

import (
	"math"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestParseAndCanonicalizeSignersValidAndSorted(t *testing.T) {
	a := testutils.TestAddress("signer_a")
	b := testutils.TestAddress("signer_b")
	c := testutils.TestAddress("signer_c")

	// Intentionally scrambled with extra spaces.
	csv := "  " + string(c) + " , " + string(a) + ", " + string(b) + " "
	got, errMsg := ParseAndCanonicalizeSigners(csv)
	uassert.Equal(t, "", errMsg)
	uassert.Equal(t, 3, len(got))
	// Must be strictly lexicographically ascending.
	uassert.True(t, string(got[0]) < string(got[1]))
	uassert.True(t, string(got[1]) < string(got[2]))
}

func TestParseSignersRejectsEmptyAndBlankTokens(t *testing.T) {
	a := testutils.TestAddress("signer_blank")

	_, err1 := ParseAndCanonicalizeSigners("   ")
	uassert.True(t, strings.Contains(err1, "empty"))

	_, err2 := ParseAndCanonicalizeSigners(string(a) + ", , " + string(a))
	uassert.True(t, strings.Contains(err2, "empty"))
}

func TestParseSignersRejectsInvalidAddress(t *testing.T) {
	a := testutils.TestAddress("signer_ok")
	_, errMsg := ParseAndCanonicalizeSigners(string(a) + ", not_a_bech32_addr")
	uassert.True(t, strings.Contains(errMsg, "invalid signer address"))
}

func TestParseSignersRejectsDuplicates(t *testing.T) {
	a := testutils.TestAddress("signer_dup_a")
	b := testutils.TestAddress("signer_dup_b")

	_, errMsg := ParseAndCanonicalizeSigners(string(a) + "," + string(b) + "," + string(a))
	uassert.True(t, strings.Contains(errMsg, "duplicate signer address"))
}

func TestParseSignersRejectsExceedingMaxSigners(t *testing.T) {
	var parts []string
	for i := 0; i < MaxSigners+1; i++ {
		parts = append(parts, string(testutils.TestAddress("max_signer_"+string(rune('A'+i)))))
	}
	_, errMsg := ParseAndCanonicalizeSigners(strings.Join(parts, ","))
	uassert.True(t, strings.Contains(errMsg, "exceeds maximum"))
}

func TestValidatePolicyAcceptsValidAndUncapped(t *testing.T) {
	s := []address{
		testutils.TestAddress("vp_1"),
		testutils.TestAddress("vp_2"),
		testutils.TestAddress("vp_3"),
	}
	uassert.Equal(t, "", ValidatePolicy(s, 2, 10_000_000, 86400, 60, 3600))
	// epochCap == 0 (uncapped) and minDelay == maxDelay == 0 are valid.
	uassert.Equal(t, "", ValidatePolicy(s, 1, 0, 3600, 0, 0))
}

func TestValidatePolicyRejectsDuplicateSignersInSlice(t *testing.T) {
	a := testutils.TestAddress("vp_dup_1")
	b := testutils.TestAddress("vp_dup_2")
	errMsg := ValidatePolicy([]address{a, b, a}, 2, 1_000_000, 3600, 10, 100)
	uassert.True(t, strings.Contains(errMsg, "duplicate signer address"))
}

func TestValidatePolicyRejectsEmptyAndInvalidSigners(t *testing.T) {
	uassert.True(t, strings.Contains(ValidatePolicy(nil, 1, 100, 60, 0, 0), "empty"))
	uassert.True(t, strings.Contains(ValidatePolicy([]address{""}, 1, 100, 60, 0, 0), "empty"))
	uassert.True(t, strings.Contains(ValidatePolicy([]address{"g1bad"}, 1, 100, 60, 0, 0), "invalid"))
}

func TestValidatePolicyRejectsThresholdBounds(t *testing.T) {
	s := []address{testutils.TestAddress("vt_1"), testutils.TestAddress("vt_2")}
	uassert.True(t, strings.Contains(ValidatePolicy(s, 0, 1_000_000, 3600, 0, 60), "at least 1"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, -1, 1_000_000, 3600, 0, 60), "at least 1"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, 3, 1_000_000, 3600, 0, 60), "exceed signer count"))
}

func TestValidatePolicyRejectsBadEpochAndDelayParams(t *testing.T) {
	s := []address{testutils.TestAddress("ve_1")}
	uassert.True(t, strings.Contains(ValidatePolicy(s, 1, -1, 3600, 0, 60), "epoch cap"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, 1, 1000, 0, 0, 60), "epoch duration"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, 1, 1000, -10, 0, 60), "epoch duration"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, 1, 1000, 60, -5, 60), "min delay"))
	uassert.True(t, strings.Contains(ValidatePolicy(s, 1, 1000, 60, 120, 60), "max delay"))
}

func TestRequiredDelaySecExactScalingAndClamping(t *testing.T) {
	const capUgnot int64 = 10_000_000 // 10 GNOT
	const minD int64 = 60             // 1m
	const maxD int64 = 3660           // 61m (span = 3600s)

	uassert.Equal(t, minD, RequiredDelaySec(0, capUgnot, minD, maxD))
	uassert.Equal(t, minD+900, RequiredDelaySec(2_500_000, capUgnot, minD, maxD))
	uassert.Equal(t, minD+1800, RequiredDelaySec(5_000_000, capUgnot, minD, maxD))
	uassert.Equal(t, minD+2700, RequiredDelaySec(7_500_000, capUgnot, minD, maxD))
	uassert.Equal(t, maxD, RequiredDelaySec(capUgnot, capUgnot, minD, maxD))
	uassert.Equal(t, maxD, RequiredDelaySec(capUgnot*5, capUgnot, minD, maxD))
}

func TestRequiredDelaySecMonotonicityProperty(t *testing.T) {
	const capUgnot int64 = 9_999_991 // prime cap
	const minD int64 = 30
	const maxD int64 = 86_430

	prev := RequiredDelaySec(0, capUgnot, minD, maxD)
	for step := int64(1); step <= 120; step++ {
		amt := (capUgnot * step) / 100
		cur := RequiredDelaySec(amt, capUgnot, minD, maxD)
		uassert.True(t, cur >= prev)
		uassert.True(t, cur >= minD && cur <= maxD)
		prev = cur
	}
	uassert.Equal(t, maxD, prev)
}

func TestRequiredDelaySecOverflowSafetyAtMaxInt64(t *testing.T) {
	// Huge span * huge amount would overflow naive int64 multiplication by >10^18x.
	const hugeCap int64 = math.MaxInt64 - 1
	const halfAmt int64 = hugeCap / 2
	const minD int64 = 100
	const maxD int64 = 1_000_000_100 // span = 1_000_000_000

	got := RequiredDelaySec(halfAmt, hugeCap, minD, maxD)
	// Expected: 100 + floor(1_000_000_000 * halfAmt / hugeCap) = 500_000_100.
	uassert.Equal(t, int64(500_000_100), got)
}

func TestRequiredDelaySecUncappedDefaultsToMaxDelay(t *testing.T) {
	uassert.Equal(t, int64(3600), RequiredDelaySec(500_000, 0, 60, 3600))
	uassert.Equal(t, int64(60), RequiredDelaySec(0, 0, 60, 3600))
	uassert.Equal(t, int64(60), RequiredDelaySec(500_000, 0, 60, 60))
}

func TestEpochCapSequentialDrawsAndExhaustion(t *testing.T) {
	const capUgnot int64 = 1_000_000
	const dur int64 = 3600
	const t0 int64 = 1_800_000_000

	st := EpochState{WindowStart: t0}

	st1, ok, msg := CheckAndConsumeEpochCap(st, 600_000, capUgnot, dur, t0+10)
	uassert.True(t, ok)
	uassert.Equal(t, "", msg)
	uassert.Equal(t, int64(400_000), RemainingEpochCap(st1, capUgnot, dur, t0+10))

	st2, ok2, msg2 := CheckAndConsumeEpochCap(st1, 400_000, capUgnot, dur, t0+20)
	uassert.True(t, ok2)
	uassert.Equal(t, "", msg2)
	uassert.Equal(t, int64(0), RemainingEpochCap(st2, capUgnot, dur, t0+20))

	// Even 1 ugnot above cap must fail without mutating state.
	st3, ok3, msg3 := CheckAndConsumeEpochCap(st2, 1, capUgnot, dur, t0+30)
	uassert.False(t, ok3)
	uassert.True(t, strings.Contains(msg3, "cap exceeded"))
	uassert.Equal(t, st2.CurrentSpent, st3.CurrentSpent)
}

func TestEpochCapBlocksBoundaryDoubleDrainAttack(t *testing.T) {
	const capUgnot int64 = 1_000_000
	const dur int64 = 3600
	const t0 int64 = 1_800_000_000

	// Drain 100% of cap 1 second before epoch boundary.
	st := EpochState{WindowStart: t0}
	st, ok, _ := CheckAndConsumeEpochCap(st, capUgnot, capUgnot, dur, t0+3599)
	uassert.True(t, ok)

	// 2 seconds later (t0 + 3601, just across the epoch boundary):
	// carryOver = ceil(1_000_000 * 3599 / 3600) = 999_723, so only 277 ugnot is available!
	rem := RemainingEpochCap(st, capUgnot, dur, t0+3601)
	uassert.Equal(t, int64(277), rem)

	// Attempting to drain another 1,000,000 (or even 278 ugnot) is blocked!
	_, okBig, _ := CheckAndConsumeEpochCap(st, capUgnot, capUgnot, dur, t0+3601)
	uassert.False(t, okBig)
	_, okOver, _ := CheckAndConsumeEpochCap(st, 278, capUgnot, dur, t0+3601)
	uassert.False(t, okOver)

	// Exact remaining 277 ugnot succeeds cleanly.
	_, okExact, _ := CheckAndConsumeEpochCap(st, 277, capUgnot, dur, t0+3601)
	uassert.True(t, okExact)
}

func TestEpochCapLinearDecayAtMidpointAndFullRollover(t *testing.T) {
	const capUgnot int64 = 1_000_000
	const dur int64 = 3600
	const t0 int64 = 1_800_000_000

	st := EpochState{WindowStart: t0}
	st, ok, _ := CheckAndConsumeEpochCap(st, capUgnot, capUgnot, dur, t0+100)
	uassert.True(t, ok)

	// At t0 + 3600 + 1800 (midpoint of next window): carryOver = 500_000 -> 500_000 available.
	uassert.Equal(t, int64(500_000), RemainingEpochCap(st, capUgnot, dur, t0+5400))
	stMid, okMid, _ := CheckAndConsumeEpochCap(st, 500_000, capUgnot, dur, t0+5400)
	uassert.True(t, okMid)
	uassert.Equal(t, int64(0), RemainingEpochCap(stMid, capUgnot, dur, t0+5400))

	// At t0 + 7200 (2 full epochs elapsed since original state `st`): full cap restored!
	uassert.Equal(t, capUgnot, RemainingEpochCap(st, capUgnot, dur, t0+7200))
	stFull, okFull, _ := CheckAndConsumeEpochCap(st, capUgnot, capUgnot, dur, t0+7200)
	uassert.True(t, okFull)
	uassert.Equal(t, int64(0), stFull.PrevSpent)
	uassert.Equal(t, capUgnot, stFull.CurrentSpent)
}

func TestEpochCapMultiEpochJumpStaysAligned(t *testing.T) {
	const capUgnot int64 = 2_000_000
	const dur int64 = 600
	const t0 int64 = 1_800_000_000

	st := EpochState{WindowStart: t0, CurrentSpent: 2_000_000}
	// Jump forward 100 epochs + 123 seconds.
	now := t0 + 100*dur + 123
	eff, adv := EffectiveEpochSpent(st, dur, now)
	uassert.Equal(t, int64(0), eff)
	uassert.Equal(t, t0+100*dur, adv.WindowStart)
	uassert.Equal(t, int64(0), adv.PrevSpent)
	uassert.Equal(t, int64(0), adv.CurrentSpent)
}

func TestEpochCapUncappedModeAndInvalidInputs(t *testing.T) {
	const t0 int64 = 1_800_000_000
	st := EpochState{WindowStart: t0}

	// Uncapped (epochCap == 0) returns MaxInt64 remaining and permits large spends.
	uassert.Equal(t, int64(math.MaxInt64), RemainingEpochCap(st, 0, 3600, t0))
	next, ok, msg := CheckAndConsumeEpochCap(st, 50_000_000, 0, 3600, t0+5)
	uassert.True(t, ok)
	uassert.Equal(t, "", msg)
	uassert.Equal(t, int64(50_000_000), next.CurrentSpent)

	// Invalid zero/negative amounts rejected.
	_, okZero, _ := CheckAndConsumeEpochCap(st, 0, 1000, 3600, t0)
	uassert.False(t, okZero)
	_, okNegCap, _ := CheckAndConsumeEpochCap(st, 100, -1, 3600, t0)
	uassert.False(t, okNegCap)
	_, okZeroDur, _ := CheckAndConsumeEpochCap(st, 100, 1000, 0, t0)
	uassert.False(t, okZeroDur)
}

func TestEpochCapNonMonotonicClockGuard(t *testing.T) {
	st := EpochState{WindowStart: 2000, CurrentSpent: 300_000, PrevSpent: 200_000}
	eff, _ := EffectiveEpochSpent(st, 3600, 1500)
	// Must conservatively preserve PrevSpent + CurrentSpent rather than underflowing elapsed.
	uassert.Equal(t, int64(500_000), eff)
}

func TestHasQuorumAndUtilizationBps(t *testing.T) {
	uassert.False(t, HasQuorum(0, 0))
	uassert.False(t, HasQuorum(1, 0))
	uassert.False(t, HasQuorum(1, 2))
	uassert.True(t, HasQuorum(2, 2))
	uassert.True(t, HasQuorum(3, 2))

	uassert.Equal(t, int64(0), UtilizationBps(0, 1_000_000))
	uassert.Equal(t, int64(0), UtilizationBps(500, 0))
	uassert.Equal(t, int64(2500), UtilizationBps(250_000, 1_000_000))
	uassert.Equal(t, int64(10_000), UtilizationBps(1_000_000, 1_000_000))
	uassert.Equal(t, int64(10_000), UtilizationBps(5_000_000, 1_000_000))
	// Overflow-safe large numbers.
	uassert.Equal(t, int64(5000), UtilizationBps(math.MaxInt64/2, math.MaxInt64-1))
}

func TestMulDivFloorCeilAndFormatHelpers(t *testing.T) {
	uassert.Equal(t, int64(33), MulDivFloor(100, 1, 3))
	uassert.Equal(t, int64(34), MulDivCeil(100, 1, 3))
	uassert.Equal(t, int64(33), MulDivCeil(99, 1, 3))
	uassert.Equal(t, int64(0), MulDivFloor(0, 100, 3))
	uassert.Equal(t, int64(0), MulDivCeil(100, 0, 3))

	// Extreme 128-bit identity: (MaxInt64 * MaxInt64) / MaxInt64 == MaxInt64.
	uassert.Equal(t, int64(math.MaxInt64), MulDivFloor(math.MaxInt64, math.MaxInt64, math.MaxInt64))
	uassert.Equal(t, int64(math.MaxInt64), MulDivCeil(math.MaxInt64, math.MaxInt64, math.MaxInt64))

	uassert.Equal(t, "1.250000 GNOT", FormatUgnot(1_250_000))
	uassert.Equal(t, "0.000042 GNOT", FormatUgnot(42))
	uassert.Equal(t, "-0.500000 GNOT", FormatUgnot(-500_000))
	uassert.Equal(t, "0s", FormatDuration(0))
	uassert.Equal(t, "1d 2h 3m 4s", FormatDuration(86400+7200+180+4))
	uassert.Equal(t, "[#####-----] 50.00%", RenderBar(500, 1000, 10))
}
