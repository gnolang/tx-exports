// Package keelrate holds the pure, stateless math behind Keel: vault share
// accounting (ERC-4626 style with a virtual offset), the agent credit score,
// rating tiers and allocation caps, the track-record equity curve, profit
// splits and the default loss waterfall.
//
// Nothing here touches state, so every rule can be read, tested and reused
// on its own. All amounts are int64 token units; all ratios are basis points
// (1 bps = 0.01%).
package keelrate

import (
	"math"
	"math/bits"
)

const (
	BPS int64 = 10_000

	// VirtualShares / VirtualAssets form the virtual offset that defeats the
	// first-depositor inflation (donation) attack: an empty vault behaves as
	// if it already held VirtualAssets backing VirtualShares, so a donation
	// cannot make a victim's deposit round down to zero shares without the
	// attacker losing ~1000x what they steal.
	VirtualShares int64 = 1_000
	VirtualAssets int64 = 1

	// EquityBase is the starting value of an agent's equity index (1.000000).
	EquityBase int64 = 1_000_000
)

// MulDiv returns a*b/c computed with a 128-bit intermediate. up=true rounds
// up, otherwise down. Inputs must be non-negative and c positive; it panics
// if the result does not fit in an int64.
func MulDiv(a, b, c int64, up bool) int64 {
	if a < 0 || b < 0 || c <= 0 {
		panic("keelrate: MulDiv needs a,b >= 0 and c > 0")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	if hi >= uint64(c) {
		panic("keelrate: MulDiv overflow")
	}
	q, r := bits.Div64(hi, lo, uint64(c))
	if up && r > 0 {
		q++
	}
	if q > uint64(math.MaxInt64) {
		panic("keelrate: MulDiv overflow")
	}
	return int64(q)
}

// ToShares converts assets to shares at the current price.
// Deposits use up=false (round down: the depositor gets no more than paid for).
func ToShares(assets, totalAssets, totalShares int64, up bool) int64 {
	return MulDiv(assets, totalShares+VirtualShares, totalAssets+VirtualAssets, up)
}

// ToAssets converts shares to assets at the current price.
// Redemptions use up=false (round down: the vault never pays out more).
func ToAssets(shares, totalAssets, totalShares int64, up bool) int64 {
	return MulDiv(shares, totalAssets+VirtualAssets, totalShares+VirtualShares, up)
}

// PricePerShare returns the value of 1e6 shares in assets (display only).
func PricePerShare(totalAssets, totalShares int64) int64 {
	return ToAssets(1_000_000, totalAssets, totalShares, false)
}

// ---------------------------------------------------------------------------
// Credit score
// ---------------------------------------------------------------------------

// Params are the realm-chosen knobs of the score.
type Params struct {
	AgeFull     int64 // blocks of history for full age points
	RefExposure int64 // minimum exposure the collateral is measured against
}

// Track is an agent's on-chain record, as the score sees it.
type Track struct {
	Cycles      int   // settled cycles (on time or late)
	Late        int   // cycles repaid after their deadline
	Defaults    int   // cycles never repaid (marked default)
	Deployed    int64 // sum of principal over settled cycles
	PnL         int64 // sum of realized profit and loss over settled cycles
	MaxDDBps    int64 // worst peak-to-trough fall of the equity index
	AgeBlocks   int64 // blocks since registration
	Collateral  int64 // first-loss collateral currently posted
	Outstanding int64 // principal currently drawn
}

// Breakdown is the score with every component exposed.
type Breakdown struct {
	Performance int // 0..35
	Drawdown    int // 0..20
	Experience  int // 0..20 (cycles 0..15 + age 0..5)
	Collateral  int // 0..15
	Bonus       int // 0..10 clean record bonus
	Penalty     int // 8 per late cycle, 25 per default
	Total       int // 0..100
	ReturnBps   int64
	CoverageBps int64
	Grade       string
	Probation   bool // fewer than ProbationCycles settled: tier capped at B
	Tier        int  // tier used for allocation (after probation cap)
}

const (
	ProbationCycles = 3
	LatePenalty     = 8
	DefaultPenalty  = 25
	DefaultCeiling  = 20 // any default caps the score here (grade C)
)

func clamp(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// ReturnBps is realized PnL over deployed capital, in bps.
func ReturnBps(pnl, deployed int64) int64 {
	if deployed <= 0 {
		return 0
	}
	neg := pnl < 0
	if neg {
		pnl = -pnl
	}
	r := MulDiv(pnl, BPS, deployed, false)
	if neg {
		return -r
	}
	return r
}

// CoverageBps is collateral over max(outstanding, RefExposure), in bps.
func CoverageBps(collateral, outstanding, ref int64) int64 {
	base := outstanding
	if base < ref {
		base = ref
	}
	if base <= 0 || collateral <= 0 {
		return 0
	}
	return MulDiv(collateral, BPS, base, false)
}

// Score computes the 0..100 credit score from on-chain data only.
//
//	Performance (0-35)  realized return on deployed capital, -10%..+10% mapped linearly
//	Drawdown    (0-20)  20 at 0% max drawdown, 0 at >=30%
//	Experience  (0-20)  1.5 per settled cycle up to 10 cycles (15) + age up to 5
//	Collateral  (0-15)  collateral / max(outstanding, ref exposure), full at 50%
//	Bonus       (0-10)  1 per on-time cycle up to 10, only while late+defaults = 0
//	Penalty             8 per late repayment, 25 per default
//	Total = clamp(sum - penalty, 0, 100); any default caps it at 20.
func Score(t Track, p Params) Breakdown {
	var b Breakdown
	b.ReturnBps = ReturnBps(t.PnL, t.Deployed)
	r := clamp(b.ReturnBps, -1000, 1000)
	b.Performance = int((r + 1000) * 35 / 2000)

	dd := clamp(t.MaxDDBps, 0, 3000)
	b.Drawdown = int(20 - dd*20/3000)

	c := t.Cycles
	if c > 10 {
		c = 10
	}
	age := clamp(t.AgeBlocks, 0, p.AgeFull)
	agePts := 0
	if p.AgeFull > 0 {
		agePts = int(age * 5 / p.AgeFull)
	}
	b.Experience = c*15/10 + agePts

	b.CoverageBps = CoverageBps(t.Collateral, t.Outstanding, p.RefExposure)
	b.Collateral = int(clamp(b.CoverageBps, 0, 5000) * 15 / 5000)

	if t.Late == 0 && t.Defaults == 0 {
		b.Bonus = c
	}
	b.Penalty = t.Late*LatePenalty + t.Defaults*DefaultPenalty

	total := b.Performance + b.Drawdown + b.Experience + b.Collateral + b.Bonus - b.Penalty
	if total < 0 {
		total = 0
	}
	if total > 100 {
		total = 100
	}
	if t.Defaults > 0 && total > DefaultCeiling {
		total = DefaultCeiling
	}
	b.Total = total
	b.Tier = TierOf(total)
	b.Grade = Grades[b.Tier]
	if t.Cycles < ProbationCycles && b.Tier < TierB {
		b.Probation = true
		b.Tier = TierB
	}
	return b
}

// ---------------------------------------------------------------------------
// Tiers and caps
// ---------------------------------------------------------------------------

const (
	TierAAA = iota
	TierAA
	TierA
	TierBBB
	TierBB
	TierB
	TierC
)

var (
	Grades    = []string{"AAA", "AA", "A", "BBB", "BB", "B", "C"}
	minScore  = []int{85, 75, 65, 55, 45, 35, 0}
	capBps    = []int64{2500, 2000, 1500, 1000, 600, 300, 0} // share of vault assets
	leverageX = []int64{10, 8, 6, 4, 3, 2, 0}                // multiple of collateral
)

// TierOf maps a score to a tier index (0 = AAA ... 6 = C).
func TierOf(score int) int {
	for i, m := range minScore {
		if score >= m {
			return i
		}
	}
	return TierC
}

// TierCapBps is the share of vault assets an agent of this tier may hold.
func TierCapBps(tier int) int64 { return capBps[tier] }

// TierLeverage is how many times its collateral an agent of this tier may hold.
func TierLeverage(tier int) int64 { return leverageX[tier] }

// TierMinScore is the lowest score of a tier.
func TierMinScore(tier int) int { return minScore[tier] }

// AllocationCap is the most principal an agent may have outstanding:
// min(tier share of vault assets, tier leverage x collateral).
func AllocationCap(tier int, vaultAssets, collateral int64) int64 {
	if tier < 0 || tier > TierC || vaultAssets <= 0 || collateral <= 0 {
		return 0
	}
	byVault := MulDiv(vaultAssets, capBps[tier], BPS, false)
	byColl, ok := mulOK(collateral, leverageX[tier])
	if !ok || byColl > byVault {
		return byVault
	}
	return byColl
}

func mulOK(a, b int64) (int64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	c := a * b
	if c/b != a {
		return 0, false
	}
	return c, true
}

// ---------------------------------------------------------------------------
// Track record
// ---------------------------------------------------------------------------

// ApplyCycle compounds one settled cycle into the equity index and returns
// the new equity, peak and max drawdown (bps). A total loss sets equity to 0.
func ApplyCycle(equity, peak, maxDD, principal, pnl int64) (int64, int64, int64) {
	if principal <= 0 {
		return equity, peak, maxDD
	}
	end := principal + pnl
	if end < 0 {
		end = 0
	}
	equity = MulDiv(equity, end, principal, false)
	if equity > peak {
		peak = equity
	}
	if peak > 0 {
		dd := MulDiv(peak-equity, BPS, peak, true)
		if dd > maxDD {
			maxDD = dd
		}
	}
	return equity, peak, maxDD
}

// SplitProfit splits a realized profit: premiumBps to the agent's
// underwriters (only if it has any), feeBps to the agent, the rest to the
// vault. Rounding favours the vault.
func SplitProfit(profit, premiumBps, feeBps int64, hasUnderwriters bool) (premium, fee, vault int64) {
	if profit <= 0 {
		return 0, 0, 0
	}
	if hasUnderwriters {
		premium = MulDiv(profit, premiumBps, BPS, false)
	}
	fee = MulDiv(profit, feeBps, BPS, false)
	vault = profit - premium - fee
	return
}

// Waterfall assigns a loss: first the agent's collateral, then (if
// useCover) the underwriters' pool, and the vault takes what is left.
func Waterfall(loss, collateral, cover int64, useCover bool) (fromCollateral, fromCover, vaultLoss int64) {
	if loss <= 0 {
		return 0, 0, 0
	}
	fromCollateral = loss
	if fromCollateral > collateral {
		fromCollateral = collateral
	}
	rest := loss - fromCollateral
	if useCover {
		fromCover = rest
		if fromCover > cover {
			fromCover = cover
		}
		rest -= fromCover
	}
	vaultLoss = rest
	return
}
