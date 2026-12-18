// Package milestone implements pure state-machine verification for
// Oracle-Gated Milestone Locks (#4): team allocations lock into Astro Lock,
// unlock only after sustained multi-window Astro Oracle TWAP persistence,
// and burn permissionlessly upon expiry if KPIs are missed.
package milestone

import (
	"errors"
	"math/overflow"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/ammmath"
	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrofun/astroiface"
)

const (
	MaxMilestones   int   = 4
	MaxTeamAllocBps int64 = 2000   // 20.00% max of total supply
	MinHoldBlocks   int64 = 129600 // ~72h @ 2s blocks
	MinShortObs     int64 = 12
	SpotFloorBps    int64 = 9000 // Spot must hold >= 90% of target on confirm
	MaxStaleBlocks  int64 = 300
)

type Spec struct {
	TargetMulBps  int64 // > 10000 (e.g. 20000 = 2.0x graduation price)
	HoldBlocks    int64 // >= MinHoldBlocks
	MinQuoteDepth int64 // > 0
	Alloc         int64 // > 0
}

type State struct {
	Spec              Spec
	TargetPriceE12    int64
	StreakStartHeight int64
	Unlocked          bool
	Burned            bool
}

type Schedule struct {
	GradPriceE12 int64
	TotalSupply  int64
	ExpireHeight int64
	Items        []State
}

func TargetPriceE12(gradPriceE12, targetMulBps int64) int64 {
	return ammmath.MulDivCeil(gradPriceE12, targetMulBps, astroiface.BPS)
}

func NewSchedule(gradPriceE12, totalSupply, expireHeight, nowHeight int64, specs []Spec) (*Schedule, error) {
	if gradPriceE12 <= 0 || totalSupply <= 0 {
		return nil, errors.New("milestone: graduation price and total supply must be positive")
	}
	if expireHeight <= nowHeight {
		return nil, errors.New("milestone: expire height must be in the future")
	}
	if len(specs) == 0 || len(specs) > MaxMilestones {
		return nil, errors.New("milestone: count must be between 1 and 4")
	}

	maxTeamAlloc := ammmath.MulDiv(totalSupply, MaxTeamAllocBps, astroiface.BPS)
	var sumAlloc int64
	prevMul := astroiface.BPS
	items := make([]State, len(specs))

	for i, sp := range specs {
		if sp.TargetMulBps <= prevMul {
			return nil, errors.New("milestone: target multipliers must strictly increase above 1.0x")
		}
		if sp.HoldBlocks < MinHoldBlocks {
			return nil, errors.New("milestone: hold duration below minimum 72h")
		}
		if sp.HoldBlocks > expireHeight-nowHeight {
			return nil, errors.New("milestone: hold duration exceeds schedule window")
		}
		if sp.MinQuoteDepth <= 0 || sp.Alloc <= 0 {
			return nil, errors.New("milestone: depth and alloc must be positive")
		}
		nextSum, ok := overflow.Add64(sumAlloc, sp.Alloc)
		if !ok {
			return nil, errors.New("milestone: allocation overflow")
		}
		sumAlloc = nextSum
		if sumAlloc > maxTeamAlloc {
			return nil, errors.New("milestone: total team allocation exceeds 20% cap")
		}

		items[i] = State{
			Spec:           sp,
			TargetPriceE12: TargetPriceE12(gradPriceE12, sp.TargetMulBps),
		}
		prevMul = sp.TargetMulBps
	}

	return &Schedule{
		GradPriceE12: gradPriceE12,
		TotalSupply:  totalSupply,
		ExpireHeight: expireHeight,
		Items:        items,
	}, nil
}

func (s *Schedule) getItem(idx int) (*State, error) {
	if s == nil || idx < 0 || idx >= len(s.Items) {
		return nil, errors.New("milestone: index out of range")
	}
	return &s.Items[idx], nil
}

// StartClock begins the persistence timer when short-window TWAP and liquidity qualify.
func (s *Schedule) StartClock(idx int, nowHeight int64, shortTWAP astroiface.OracleTWAP) error {
	it, err := s.getItem(idx)
	if err != nil {
		return err
	}
	if it.Unlocked || it.Burned {
		return errors.New("milestone: tranche already finalized")
	}
	if nowHeight > s.ExpireHeight {
		return errors.New("milestone: schedule expired")
	}
	if it.StreakStartHeight > 0 {
		return errors.New("milestone: clock already started")
	}
	if err := astroiface.ValidateOracleTWAP(shortTWAP); err != nil {
		return err
	}
	if nowHeight < shortTWAP.LastH || nowHeight-shortTWAP.LastH > MaxStaleBlocks {
		return errors.New("milestone: short TWAP stale")
	}
	if shortTWAP.ObsCount < MinShortObs {
		return errors.New("milestone: insufficient oracle observations")
	}
	if shortTWAP.PriceE12 < it.TargetPriceE12 {
		return errors.New("milestone: TWAP below target price")
	}
	if shortTWAP.QuoteDepth < it.Spec.MinQuoteDepth {
		return errors.New("milestone: quote depth below minimum")
	}
	it.StreakStartHeight = nowHeight
	return nil
}

// ConfirmUnlock checks long-window TWAP + spot floor after HoldBlocks; resets clock on manipulation/dip.
func (s *Schedule) ConfirmUnlock(idx int, nowHeight int64, longTWAP astroiface.OracleTWAP) (released int64, reset bool, err error) {
	it, err := s.getItem(idx)
	if err != nil {
		return 0, false, err
	}
	if it.Unlocked || it.Burned {
		return 0, false, errors.New("milestone: tranche already finalized")
	}
	if nowHeight > s.ExpireHeight {
		return 0, false, errors.New("milestone: schedule expired")
	}
	if it.StreakStartHeight <= 0 {
		return 0, false, errors.New("milestone: clock not started")
	}
	if nowHeight-it.StreakStartHeight < it.Spec.HoldBlocks {
		return 0, false, errors.New("milestone: hold duration not yet satisfied")
	}
	if err := astroiface.ValidateOracleTWAP(longTWAP); err != nil {
		return 0, false, err
	}
	if nowHeight < longTWAP.LastH || nowHeight-longTWAP.LastH > MaxStaleBlocks {
		return 0, false, errors.New("milestone: long TWAP stale")
	}

	spotFloor := ammmath.MulDiv(it.TargetPriceE12, SpotFloorBps, astroiface.BPS)
	if longTWAP.ObsCount < MinShortObs ||
		longTWAP.PriceE12 < it.TargetPriceE12 ||
		longTWAP.SpotE12 < spotFloor ||
		longTWAP.QuoteDepth < it.Spec.MinQuoteDepth {
		it.StreakStartHeight = 0
		return 0, true, nil
	}

	it.Unlocked = true
	return it.Spec.Alloc, false, nil
}

// BurnExpired marks an unmet tranche as permanently burned once ExpireHeight has passed.
func (s *Schedule) BurnExpired(idx int, nowHeight int64) (int64, error) {
	it, err := s.getItem(idx)
	if err != nil {
		return 0, err
	}
	if nowHeight <= s.ExpireHeight {
		return 0, errors.New("milestone: schedule has not expired yet")
	}
	if it.Unlocked {
		return 0, errors.New("milestone: already unlocked")
	}
	if it.Burned {
		return 0, errors.New("milestone: already burned")
	}
	it.Burned = true
	return it.Spec.Alloc, nil
}
