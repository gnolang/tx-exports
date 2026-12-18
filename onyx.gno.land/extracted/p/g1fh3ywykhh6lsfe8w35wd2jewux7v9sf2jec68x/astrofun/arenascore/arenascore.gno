// Package arenascore implements anti-wash-trade ranking and capped
// Liquidity Boost distribution for Liquidity Arena seasons (#5).
package arenascore

import (
	"math/overflow"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
)

const BPS int64 = 10000

type Params struct {
	MaxLockBonusBps     int64
	HolderRef           int64
	FeeMultiplier       int64
	MinRaisedToWin      int64
	MinQualHolders      int64
	MaxBoostOfRaisedBps int64
	RankSharesBps       [3]int64
}

type Entry struct {
	LaunchID      string
	RaisedQuote   int64
	TokensSold    int64
	TokensLocked  int64
	RealFeesQuote int64
	QualHolders   int64
}

type BoostAward struct {
	Rank       int
	LaunchID   string
	Score      int64
	BoostQuote int64
}

func DefaultParams() Params {
	return Params{
		MaxLockBonusBps:     5000,       // +50% max lock bonus
		HolderRef:           50,         // 50 qualified holders for 100% fee weight
		FeeMultiplier:       10,         // 10x real fee weight (max fee feedback 15% * 10 = 1.5x, capped below 25% & locked in LP)
		MinRaisedToWin:      5000000000, // 5,000 quote units (6 decimals)
		MinQualHolders:      20,
		MaxBoostOfRaisedBps: 2500, // boost <= 25% of token's raised quote
		RankSharesBps:       [3]int64{5000, 3000, 2000},
	}
}

func ValidateParams(p Params) {
	if p.MaxLockBonusBps < 0 || p.MaxLockBonusBps > BPS {
		panic("arenascore: invalid max lock bonus bps")
	}
	if p.HolderRef <= 0 || p.FeeMultiplier < 0 {
		panic("arenascore: invalid holder ref or fee multiplier")
	}
	if p.MinRaisedToWin < 0 || p.MinQualHolders < 0 {
		panic("arenascore: negative eligibility threshold")
	}
	if p.MaxBoostOfRaisedBps <= 0 || p.MaxBoostOfRaisedBps > BPS {
		panic("arenascore: invalid boost cap bps")
	}
	var sumShares int64
	for _, s := range p.RankSharesBps {
		if s < 0 {
			panic("arenascore: negative rank share")
		}
		sumShares += s
	}
	if sumShares > BPS {
		panic("arenascore: rank shares exceed 100%")
	}
}

func validateEntry(e Entry) {
	if e.LaunchID == "" {
		panic("arenascore: empty launch id")
	}
	if e.RaisedQuote < 0 || e.TokensSold < 0 || e.TokensLocked < 0 || e.RealFeesQuote < 0 || e.QualHolders < 0 {
		panic("arenascore: negative entry metric")
	}
}

// Score computes anti-wash-trade ranking score without float64.
func Score(e Entry, p Params) int64 {
	ValidateParams(p)
	validateEntry(e)

	lockRatioBps := int64(0)
	if e.TokensSold > 0 && e.TokensLocked > 0 {
		lockRatioBps = ammmath.MulDiv(e.TokensLocked, BPS, e.TokensSold)
		if lockRatioBps > p.MaxLockBonusBps {
			lockRatioBps = p.MaxLockBonusBps
		}
	}

	holderFactorBps := ammmath.MulDiv(e.QualHolders, BPS, p.HolderRef)
	if holderFactorBps > BPS {
		holderFactorBps = BPS
	}

	lockBonus := ammmath.MulDiv(e.RaisedQuote, lockRatioBps, BPS)
	feeWeightFactor := p.FeeMultiplier * holderFactorBps
	feeScore := ammmath.MulDiv(e.RealFeesQuote, feeWeightFactor, BPS)

	s1, ok := overflow.Add64(e.RaisedQuote, lockBonus)
	if !ok {
		panic("arenascore: score overflow")
	}
	s2, ok := overflow.Add64(s1, feeScore)
	if !ok {
		panic("arenascore: score overflow")
	}
	return s2
}

type scoredEntry struct {
	entry Entry
	score int64
}

func betterEntry(a, b scoredEntry) bool {
	if a.score != b.score {
		return a.score > b.score
	}
	if a.entry.RaisedQuote != b.entry.RaisedQuote {
		return a.entry.RaisedQuote > b.entry.RaisedQuote
	}
	if a.entry.QualHolders != b.entry.QualHolders {
		return a.entry.QualHolders > b.entry.QualHolders
	}
	return a.entry.LaunchID < b.entry.LaunchID
}

// RankAndAllocateBoost deterministically ranks qualified tokens and returns capped LP boost + rollover.
// Conservation: sum(award.BoostQuote) + rollover == boostPool.
func RankAndAllocateBoost(entries []Entry, boostPool int64, p Params) ([]BoostAward, int64) {
	ValidateParams(p)
	if boostPool < 0 {
		panic("arenascore: negative boost pool")
	}

	seen := make(map[string]bool, len(entries))
	qualified := make([]scoredEntry, 0, len(entries))
	for _, e := range entries {
		sc := Score(e, p)
		if seen[e.LaunchID] {
			panic("arenascore: duplicate launch id")
		}
		seen[e.LaunchID] = true

		if e.RaisedQuote >= p.MinRaisedToWin && e.QualHolders >= p.MinQualHolders {
			qualified = append(qualified, scoredEntry{entry: e, score: sc})
		}
	}

	for i := 1; i < len(qualified); i++ {
		cur := qualified[i]
		j := i - 1
		for j >= 0 && betterEntry(cur, qualified[j]) {
			qualified[j+1] = qualified[j]
			j--
		}
		qualified[j+1] = cur
	}

	winners := 3
	if len(qualified) < winners {
		winners = len(qualified)
	}

	awards := make([]BoostAward, 0, winners)
	var spent int64
	for i := 0; i < winners; i++ {
		it := qualified[i]
		raw := ammmath.MulDiv(boostPool, p.RankSharesBps[i], BPS)
		capAmt := ammmath.MulDiv(it.entry.RaisedQuote, p.MaxBoostOfRaisedBps, BPS)
		award := raw
		if award > capAmt {
			award = capAmt
		}
		spent += award
		awards = append(awards, BoostAward{
			Rank:       i + 1,
			LaunchID:   it.entry.LaunchID,
			Score:      it.score,
			BoostQuote: award,
		})
	}

	return awards, boostPool - spent
}
