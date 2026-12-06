// Package vaultmath provides overflow-safe, deterministic integer accounting
// primitives for Anthesis copy-trading vaults.
//
// All calculations use fixed-point integers (zero floats) and explicit rounding
// directions so rounding dust stays inside the vault rather than leaking to
// arbitrageurs or inflating follower fee charges.
package vaultmath

const (
	// BPSDenominator represents 100.00% in basis points.
	BPSDenominator int64 = 10_000

	// VirtualShares and VirtualAssets follow the ERC-4626 virtual-offset
	// inflation defense so a malicious first depositor cannot donate tokens to
	// round subsequent depositors' shares down to zero.
	VirtualShares int64 = 1_000
	VirtualAssets int64 = 1

	// SharePriceScale scales NAVPerShare such that an empty vault (0 assets,
	// 0 shares, virtual ratio 1:1000) reports InitialNAVPerShare = 1_000_000
	// (1.000000 in 6-decimal fixed point).
	SharePriceScale    int64 = 1_000_000_000
	InitialNAVPerShare int64 = 1_000_000

	maxInt64 int64 = 1<<63 - 1
)

// MulDivDown computes floor(a * b / denom) using exact 128-bit intermediate
// arithmetic. Panics on negative inputs, division by zero, or int64 overflow.
func MulDivDown(a, b, denom int64) int64 {
	if a < 0 || b < 0 {
		panic("vaultmath: negative operand")
	}
	if denom <= 0 {
		panic("vaultmath: non-positive denominator")
	}
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := mul64To128(uint64(a), uint64(b))
	q, _ := div128By64(hi, lo, uint64(denom))
	if q > uint64(maxInt64) {
		panic("vaultmath: int64 overflow")
	}
	return int64(q)
}

// MulDivUp computes ceil(a * b / denom) using exact 128-bit intermediate
// arithmetic. Panics on negative inputs, division by zero, or int64 overflow.
func MulDivUp(a, b, denom int64) int64 {
	if a < 0 || b < 0 {
		panic("vaultmath: negative operand")
	}
	if denom <= 0 {
		panic("vaultmath: non-positive denominator")
	}
	if a == 0 || b == 0 {
		return 0
	}
	hi, lo := mul64To128(uint64(a), uint64(b))
	q, rem := div128By64(hi, lo, uint64(denom))
	if rem > 0 {
		if q >= uint64(maxInt64) {
			panic("vaultmath: int64 overflow")
		}
		q++
	} else if q > uint64(maxInt64) {
		panic("vaultmath: int64 overflow")
	}
	return int64(q)
}

// PreviewDeposit returns the shares minted for depositing assets, rounded down
// in favor of existing vault shareholders.
func PreviewDeposit(assets, totalAssets, totalShares int64) int64 {
	if assets < 0 || totalAssets < 0 || totalShares < 0 {
		panic("vaultmath: negative vault balance")
	}
	if assets == 0 {
		return 0
	}
	effAssets := safeAddInt64(totalAssets, VirtualAssets)
	effShares := safeAddInt64(totalShares, VirtualShares)
	return MulDivDown(assets, effShares, effAssets)
}

// PreviewMint returns the assets required to mint exact shares, rounded up in
// favor of the vault.
func PreviewMint(shares, totalAssets, totalShares int64) int64 {
	if shares < 0 || totalAssets < 0 || totalShares < 0 {
		panic("vaultmath: negative vault balance")
	}
	if shares == 0 {
		return 0
	}
	effAssets := safeAddInt64(totalAssets, VirtualAssets)
	effShares := safeAddInt64(totalShares, VirtualShares)
	return MulDivUp(shares, effAssets, effShares)
}

// PreviewRedeem returns the assets released when burning shares, rounded down
// in favor of remaining vault shareholders.
func PreviewRedeem(shares, totalAssets, totalShares int64) int64 {
	if shares < 0 || totalAssets < 0 || totalShares < 0 {
		panic("vaultmath: negative vault balance")
	}
	if shares == 0 {
		return 0
	}
	effAssets := safeAddInt64(totalAssets, VirtualAssets)
	effShares := safeAddInt64(totalShares, VirtualShares)
	return MulDivDown(shares, effAssets, effShares)
}

// PreviewWithdraw returns the shares burned to withdraw exact assets, rounded
// up in favor of remaining vault shareholders.
func PreviewWithdraw(assets, totalAssets, totalShares int64) int64 {
	if assets < 0 || totalAssets < 0 || totalShares < 0 {
		panic("vaultmath: negative vault balance")
	}
	if assets == 0 {
		return 0
	}
	effAssets := safeAddInt64(totalAssets, VirtualAssets)
	effShares := safeAddInt64(totalShares, VirtualShares)
	return MulDivUp(assets, effShares, effAssets)
}

// NAVPerShare returns the current vault share price scaled by 1e6 (baseline
// InitialNAVPerShare = 1_000_000 for an empty vault).
func NAVPerShare(totalAssets, totalShares int64) int64 {
	if totalAssets < 0 || totalShares < 0 {
		panic("vaultmath: negative vault balance")
	}
	effAssets := safeAddInt64(totalAssets, VirtualAssets)
	effShares := safeAddInt64(totalShares, VirtualShares)
	return MulDivDown(effAssets, SharePriceScale, effShares)
}

// UpdateWeightedHWM computes the updated share-weighted High-Water-Mark NAV per
// share when a follower adds newShares at currentNAV on top of oldShares at
// oldHWM. Using share weighting prevents both overcharging fees on fresh
// deposits and diluting unpaid profit via dust deposits.
func UpdateWeightedHWM(oldShares, oldHWM, newShares, currentNAV int64) int64 {
	if oldShares < 0 || oldHWM < 0 || newShares < 0 || currentNAV <= 0 {
		panic("vaultmath: invalid HWM parameters")
	}
	if newShares == 0 {
		return oldHWM
	}
	if oldShares == 0 || oldHWM == 0 {
		return currentNAV
	}
	total := safeAddInt64(oldShares, newShares)
	hi1, lo1 := mul64To128(uint64(oldShares), uint64(oldHWM))
	hi2, lo2 := mul64To128(uint64(newShares), uint64(currentNAV))
	sumHi, sumLo := add128(hi1, lo1, hi2, lo2)
	q, _ := div128By64(sumHi, sumLo, uint64(total))
	if q > uint64(maxInt64) {
		panic("vaultmath: HWM overflow")
	}
	return int64(q)
}

// CalcHWMPerfFee computes the High-Water-Mark performance fee owed on a
// redemption of grossAssets. Cost basis is rounded up and fee is rounded down
// so followers are never overcharged.
func CalcHWMPerfFee(grossAssets, followerHWM, currentNAV, perfFeeBps int64) (feeAssets, netAssets int64) {
	if grossAssets < 0 || followerHWM < 0 || currentNAV < 0 || perfFeeBps < 0 || perfFeeBps > BPSDenominator {
		panic("vaultmath: invalid fee parameters")
	}
	if grossAssets == 0 || perfFeeBps == 0 || followerHWM == 0 || currentNAV <= followerHWM {
		return 0, grossAssets
	}
	costAtHWM := MulDivUp(grossAssets, followerHWM, currentNAV)
	if grossAssets <= costAtHWM {
		return 0, grossAssets
	}
	profit := grossAssets - costAtHWM
	feeAssets = MulDivDown(profit, perfFeeBps, BPSDenominator)
	netAssets = grossAssets - feeAssets
	return feeAssets, netAssets
}

// DrawdownBps computes peak-to-trough drawdown in basis points (0..10000).
func DrawdownBps(peakNAV, currentNAV int64) int64 {
	if peakNAV <= 0 || currentNAV >= peakNAV {
		return 0
	}
	if currentNAV <= 0 {
		return BPSDenominator
	}
	return MulDivDown(peakNAV-currentNAV, BPSDenominator, peakNAV)
}

// ROIBps returns the signed return on investment in basis points relative to
// initialNAV.
func ROIBps(initialNAV, currentNAV int64) int64 {
	if initialNAV <= 0 {
		return 0
	}
	if currentNAV >= initialNAV {
		return MulDivDown(currentNAV-initialNAV, BPSDenominator, initialNAV)
	}
	return -MulDivDown(initialNAV-currentNAV, BPSDenominator, initialNAV)
}

// CheckTradeSizeCap returns true when tradeAmount is positive and within
// maxTradeBps of vaultNAV.
func CheckTradeSizeCap(tradeAmount, vaultNAV, maxTradeBps int64) bool {
	if tradeAmount <= 0 || vaultNAV <= 0 || maxTradeBps <= 0 || maxTradeBps > BPSDenominator {
		return false
	}
	maxAllowed := MulDivDown(vaultNAV, maxTradeBps, BPSDenominator)
	return tradeAmount <= maxAllowed
}

// MinOutputForSlippage computes the minimum acceptable output amount given a
// benchmark quote and maxSlippageBps tolerance.
func MinOutputForSlippage(quotedOut, maxSlippageBps int64) int64 {
	if quotedOut < 0 || maxSlippageBps < 0 || maxSlippageBps > BPSDenominator {
		panic("vaultmath: invalid slippage parameters")
	}
	if quotedOut == 0 {
		return 0
	}
	return MulDivUp(quotedOut, BPSDenominator-maxSlippageBps, BPSDenominator)
}

func safeAddInt64(a, b int64) int64 {
	if a > maxInt64-b {
		panic("vaultmath: int64 addition overflow")
	}
	return a + b
}

func mul64To128(a, b uint64) (hi, lo uint64) {
	const mask32 uint64 = (1 << 32) - 1
	a0 := a & mask32
	a1 := a >> 32
	b0 := b & mask32
	b1 := b >> 32

	p00 := a0 * b0
	p01 := a0 * b1
	p10 := a1 * b0
	p11 := a1 * b1

	mid := (p00 >> 32) + (p01 & mask32) + (p10 & mask32)
	lo = (p00 & mask32) | (mid << 32)
	hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32)
	return hi, lo
}

func add128(hi1, lo1, hi2, lo2 uint64) (hi, lo uint64) {
	lo = lo1 + lo2
	var carry uint64
	if lo < lo1 {
		carry = 1
	}
	hi = hi1 + hi2 + carry
	if hi < hi1 || (carry == 1 && hi == hi1) {
		panic("vaultmath: uint128 addition overflow")
	}
	return hi, lo
}

func div128By64(hi, lo, d uint64) (q, rem uint64) {
	if d == 0 {
		panic("vaultmath: divide by zero")
	}
	if hi == 0 {
		return lo / d, lo % d
	}
	if hi >= d {
		panic("vaultmath: uint64 quotient overflow")
	}
	rem = hi
	for i := 0; i < 64; i++ {
		carry := lo >> 63
		lo <<= 1
		remTop := rem >> 63
		rem = (rem << 1) | carry
		q <<= 1
		if remTop == 1 || rem >= d {
			rem -= d
			q |= 1
		}
	}
	return q, rem
}
