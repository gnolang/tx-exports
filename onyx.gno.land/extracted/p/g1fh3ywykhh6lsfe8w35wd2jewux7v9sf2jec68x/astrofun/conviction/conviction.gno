// Package conviction implements integer-only math for Launchpad V2's
// Anti-Snipe Decay Fee, Astro Lock tier discounts/weights, exact fee conservation,
// and an O(1) weighted YieldAccumulator ("Sniper Tax -> Believer Yield").
package conviction

import (
	"math/overflow"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
)

type Tier uint8

const (
	TierLiquid Tier = 0 // 0d: unlocked trade
	Tier7D     Tier = 1 // 7d: 302,400 blocks @ 2s
	Tier30D    Tier = 2 // 30d: 1,296,000 blocks @ 2s
	Tier90D    Tier = 3 // 90d: 3,888,000 blocks @ 2s

	BPS     int64 = 10000
	Scale12 int64 = 1000000000000
)

type FeeParams struct {
	MaxFeeBps        int64
	BaseFeeBps       int64
	MinFeeBps        int64
	DecayBlocks      int64
	CreatorShareBps  int64
	ArenaShareBps    int64
	YieldBaseShareBps int64
}

type FeeSplit struct {
	Gross      int64
	Net        int64
	TotalFee   int64
	SniperFee  int64
	BaseFee    int64
	YieldVault int64
	Creator    int64
	Arena      int64
	Protocol   int64
}

type YieldAccumulator struct {
	AccPerWeight   int64
	TotalWeight    int64
	Carry          int64
	TotalDeposited int64
	TotalClaimed   int64
}

type Position struct {
	Weight     int64
	RewardDebt int64
	Closed     bool
}

func DefaultFeeParams() FeeParams {
	return FeeParams{
		MaxFeeBps:         500,  // 5.0%
		BaseFeeBps:        120,  // 1.2%
		MinFeeBps:         80,   // 0.8%
		DecayBlocks:       1800, // ~1h @ 2s blocks
		CreatorShareBps:   4000, // 40% of base fee
		ArenaShareBps:     1500, // 15% of base fee when in Arena
		YieldBaseShareBps: 2000, // 20% of base fee + 100% of sniper surcharge
	}
}

func ValidateFeeParams(p FeeParams) {
	if p.MinFeeBps < 0 || p.BaseFeeBps < p.MinFeeBps || p.MaxFeeBps < p.BaseFeeBps || p.MaxFeeBps >= BPS {
		panic("conviction: invalid fee bps hierarchy")
	}
	if p.DecayBlocks < 0 {
		panic("conviction: negative decay blocks")
	}
	if p.CreatorShareBps < 0 || p.ArenaShareBps < 0 || p.YieldBaseShareBps < 0 {
		panic("conviction: negative fee share")
	}
	if p.CreatorShareBps+p.ArenaShareBps+p.YieldBaseShareBps > BPS {
		panic("conviction: fee shares exceed 100%")
	}
}

func TierDiscountBps(t Tier) int64 {
	switch t {
	case TierLiquid:
		return 0
	case Tier7D:
		return 100
	case Tier30D:
		return 220
	case Tier90D:
		return 350
	default:
		panic("conviction: unknown lock tier")
	}
}

func TierWeightMul(t Tier) int64 {
	switch t {
	case TierLiquid:
		return 0
	case Tier7D:
		return 100 // 1.00x
	case Tier30D:
		return 175 // 1.75x
	case Tier90D:
		return 300 // 3.00x
	default:
		panic("conviction: unknown lock tier")
	}
}

func TierLockBlocks(t Tier) int64 {
	switch t {
	case TierLiquid:
		return 0
	case Tier7D:
		return 302400
	case Tier30D:
		return 1296000
	case Tier90D:
		return 3888000
	default:
		panic("conviction: unknown lock tier")
	}
}

func DecayFeeBps(elapsedBlocks int64, p FeeParams) int64 {
	ValidateFeeParams(p)
	if elapsedBlocks < 0 {
		panic("conviction: negative elapsed blocks")
	}
	if p.DecayBlocks == 0 || elapsedBlocks >= p.DecayBlocks {
		return p.BaseFeeBps
	}
	reduction := ammmath.MulDiv(p.MaxFeeBps-p.BaseFeeBps, elapsedBlocks, p.DecayBlocks)
	return p.MaxFeeBps - reduction
}

func EffectiveFeeBps(elapsedBlocks int64, t Tier, p FeeParams) int64 {
	decay := DecayFeeBps(elapsedBlocks, p)
	disc := TierDiscountBps(t)
	eff := decay - disc
	if eff < p.MinFeeBps {
		return p.MinFeeBps
	}
	return eff
}

// SplitTradeFee computes exact conserved fee splits (YieldVault + Creator + Arena + Protocol == TotalFee).
func SplitTradeFee(gross, elapsedBlocks int64, t Tier, inArena bool, p FeeParams) FeeSplit {
	if gross <= 0 {
		panic("conviction: gross must be positive")
	}
	eff := EffectiveFeeBps(elapsedBlocks, t, p)
	sniperBps := int64(0)
	if eff > p.BaseFeeBps {
		sniperBps = eff - p.BaseFeeBps
	}
	totalFee := ammmath.MulDiv(gross, eff, BPS)
	sniperFee := ammmath.MulDiv(gross, sniperBps, BPS)
	if sniperFee > totalFee {
		sniperFee = totalFee
	}
	baseFee := totalFee - sniperFee
	net := gross - totalFee

	creator := ammmath.MulDiv(baseFee, p.CreatorShareBps, BPS)
	arena := int64(0)
	if inArena {
		arena = ammmath.MulDiv(baseFee, p.ArenaShareBps, BPS)
	}
	yieldFromBase := ammmath.MulDiv(baseFee, p.YieldBaseShareBps, BPS)
	yieldVault := sniperFee + yieldFromBase
	protocol := totalFee - creator - arena - yieldVault

	return FeeSplit{
		Gross:      gross,
		Net:        net,
		TotalFee:   totalFee,
		SniperFee:  sniperFee,
		BaseFee:    baseFee,
		YieldVault: yieldVault,
		Creator:    creator,
		Arena:      arena,
		Protocol:   protocol,
	}
}

// LockWeight calculates weighted units for a non-liquid Astro Lock deposit.
func LockWeight(amount int64, t Tier) int64 {
	if amount <= 0 {
		panic("conviction: lock amount must be positive")
	}
	if t == TierLiquid {
		panic("conviction: liquid tier has no lock weight")
	}
	mul := TierWeightMul(t)
	w := ammmath.MulDiv(amount, mul, 100)
	if w <= 0 {
		panic("conviction: lock weight rounded to zero")
	}
	return w
}

func NewYieldAccumulator() *YieldAccumulator {
	return &YieldAccumulator{}
}

// Deposit adds yield revenue to the O(1) accumulator, buffering into Carry if TotalWeight == 0.
func (a *YieldAccumulator) Deposit(amount int64) {
	if amount < 0 {
		panic("conviction: negative deposit")
	}
	if amount == 0 {
		return
	}
	nextDep, ok := overflow.Add64(a.TotalDeposited, amount)
	if !ok {
		panic("conviction: deposit overflow")
	}
	a.TotalDeposited = nextDep

	if a.TotalWeight == 0 {
		nextCarry, ok := overflow.Add64(a.Carry, amount)
		if !ok {
			panic("conviction: carry overflow")
		}
		a.Carry = nextCarry
		return
	}
	delta := ammmath.MulDiv(amount, Scale12, a.TotalWeight)
	nextAcc, ok := overflow.Add64(a.AccPerWeight, delta)
	if !ok {
		panic("conviction: acc overflow")
	}
	a.AccPerWeight = nextAcc
}

// AddPosition registers a new locked weight; late joiners start at current AccPerWeight.
func (a *YieldAccumulator) AddPosition(weight int64) Position {
	if weight <= 0 {
		panic("conviction: position weight must be positive")
	}
	wasEmpty := a.TotalWeight == 0
	nextTotal, ok := overflow.Add64(a.TotalWeight, weight)
	if !ok {
		panic("conviction: total weight overflow")
	}
	pos := Position{
		Weight:     weight,
		RewardDebt: a.AccPerWeight,
		Closed:     false,
	}
	a.TotalWeight = nextTotal
	if wasEmpty && a.Carry > 0 {
		delta := ammmath.MulDiv(a.Carry, Scale12, a.TotalWeight)
		nextAcc, ok := overflow.Add64(a.AccPerWeight, delta)
		if !ok {
			panic("conviction: carry flush overflow")
		}
		a.AccPerWeight = nextAcc
		a.Carry = 0
	}
	return pos
}

func (a *YieldAccumulator) Pending(pos Position) int64 {
	if pos.Closed || pos.Weight <= 0 {
		return 0
	}
	diff := a.AccPerWeight - pos.RewardDebt
	if diff <= 0 {
		return 0
	}
	return ammmath.MulDiv(pos.Weight, diff, Scale12)
}

func (a *YieldAccumulator) Claim(pos *Position) int64 {
	if pos == nil || pos.Closed {
		panic("conviction: cannot claim closed or nil position")
	}
	payout := a.Pending(*pos)
	pos.RewardDebt = a.AccPerWeight
	if payout > 0 {
		nextClaimed, ok := overflow.Add64(a.TotalClaimed, payout)
		if !ok {
			panic("conviction: total claimed overflow")
		}
		if nextClaimed > a.TotalDeposited {
			panic("conviction: solvency invariant violated")
		}
		a.TotalClaimed = nextClaimed
	}
	return payout
}

func (a *YieldAccumulator) ClosePosition(pos *Position) int64 {
	if pos == nil || pos.Closed {
		panic("conviction: position already closed")
	}
	if pos.Weight <= 0 || pos.Weight > a.TotalWeight {
		panic("conviction: invalid weight on close")
	}
	payout := a.Claim(pos)
	pos.Closed = true
	a.TotalWeight -= pos.Weight
	return payout
}
