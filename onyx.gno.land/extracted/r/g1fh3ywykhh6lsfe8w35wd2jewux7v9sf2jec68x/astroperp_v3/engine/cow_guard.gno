package engine

import (
	"chain"
	"strconv"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astroperp_v3/types"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxCowTraderWindowSec = int64(86400) // max 24h rolling discount window
	MaxCowCooldownSec     = int64(3600)  // max 1h anti-wash cooldown
)

type cowTraderUsage struct {
	windowStart    int64
	usedUSD        uint64
	lastDiscountAt int64
	lastIsBuy      bool
}

type cowPairState struct {
	pairKey string
	lastAt  int64
}

var (
	cowTraderUsages avl.Tree // trader.String()+"|"+marketID -> *cowTraderUsage
	cowPairLast     avl.Tree // marketID -> *cowPairState
)

func cowUsageKey(trader address, marketID string) string {
	return trader.String() + "|" + marketID
}

func validateCowGuardCfg(cfg types.MarketConfig) {
	if cfg.CowTraderWindowSec < 0 || cfg.CowTraderWindowSec > MaxCowTraderWindowSec {
		panic(ErrInvalidConfig)
	}
	if cfg.CowTraderWindowCapUSD > 0 && cfg.CowTraderWindowSec == 0 {
		panic(ErrInvalidConfig)
	}
	if cfg.CowTraderCooldownSec < 0 || cfg.CowTraderCooldownSec > MaxCowCooldownSec ||
		cfg.CowFlipCooldownSec < 0 || cfg.CowFlipCooldownSec > MaxCowCooldownSec ||
		cfg.CowPairCooldownSec < 0 || cfg.CowPairCooldownSec > MaxCowCooldownSec {
		panic(ErrInvalidConfig)
	}
}

func SetCowDiscountGuard(
	cur realm,
	marketID string,
	windowSec int64,
	windowCapUSD uint64,
	cooldownSec int64,
	flipCooldownSec int64,
	pairCooldownSec int64,
) {
	assertAdmin(cur)
	rec, ok := getMarket(marketID)
	if !ok {
		panic(ErrMarketNotFound)
	}
	cfg := rec.cfg
	cfg.CowTraderWindowSec = windowSec
	cfg.CowTraderWindowCapUSD = windowCapUSD
	cfg.CowTraderCooldownSec = cooldownSec
	cfg.CowFlipCooldownSec = flipCooldownSec
	cfg.CowPairCooldownSec = pairCooldownSec
	validateCowGuardCfg(cfg)
	rec.cfg = cfg

	chain.Emit(
		"CowDiscountGuardUpdated",
		"market_id", marketID,
		"window_sec", strconv.FormatInt(windowSec, 10),
		"window_cap_usd", strconv.FormatUint(windowCapUSD, 10),
		"cooldown_sec", strconv.FormatInt(cooldownSec, 10),
		"flip_cooldown_sec", strconv.FormatInt(flipCooldownSec, 10),
		"pair_cooldown_sec", strconv.FormatInt(pairCooldownSec, 10),
	)
}

func GetCowTraderUsage(trader address, marketID string) (windowStart int64, usedUSD uint64, lastDiscountAt int64, lastIsBuy bool, ok bool) {
	if !trader.IsValid() || marketID == "" {
		return 0, 0, 0, false, false
	}
	v := cowTraderUsages.Get(cowUsageKey(trader, marketID))
	if v == nil {
		return 0, 0, 0, false, false
	}
	u := v.(*cowTraderUsage)
	return u.windowStart, u.usedUSD, u.lastDiscountAt, u.lastIsBuy, true
}

func cowRemainingDiscountCap(
	cfg types.MarketConfig,
	trader address,
	isBuy bool,
	requestedUSD uint64,
	alreadyBatchAllocatedUSD uint64,
	now int64,
) uint64 {
	if requestedUSD == 0 {
		return 0
	}
	var u *cowTraderUsage
	if v := cowTraderUsages.Get(cowUsageKey(trader, cfg.MarketID)); v != nil {
		u = v.(*cowTraderUsage)
		if cfg.CowTraderCooldownSec > 0 && now < u.lastDiscountAt+cfg.CowTraderCooldownSec {
			return 0
		}
		if cfg.CowFlipCooldownSec > 0 && isBuy != u.lastIsBuy && now < u.lastDiscountAt+cfg.CowFlipCooldownSec {
			return 0
		}
	}
	if cfg.CowTraderWindowCapUSD > 0 {
		var used uint64
		if u != nil && cfg.CowTraderWindowSec > 0 && now < u.windowStart+cfg.CowTraderWindowSec {
			used = u.usedUSD
		}
		used = satAdd64(used, alreadyBatchAllocatedUSD)
		rem := subSat64(cfg.CowTraderWindowCapUSD, used)
		if requestedUSD > rem {
			return rem
		}
	}
	return requestedUSD
}

func canonicalPairKey(a, b string) string {
	if a <= b {
		return a + "|" + b
	}
	return b + "|" + a
}

func isCowPairInCooldown(marketID, pairKey string, cooldownSec, now int64) bool {
	if cooldownSec <= 0 || pairKey == "" {
		return false
	}
	v := cowPairLast.Get(marketID)
	if v == nil {
		return false
	}
	st := v.(*cowPairState)
	return st.pairKey == pairKey && now < st.lastAt+cooldownSec
}

func recordCowTraderDiscount(cfg types.MarketConfig, trader address, isBuy bool, matchedUSD uint64, now int64) {
	if matchedUSD == 0 {
		return
	}
	if cfg.CowTraderWindowSec == 0 && cfg.CowTraderWindowCapUSD == 0 && cfg.CowTraderCooldownSec == 0 && cfg.CowFlipCooldownSec == 0 {
		return
	}
	key := cowUsageKey(trader, cfg.MarketID)
	v := cowTraderUsages.Get(key)
	if v == nil {
		cowTraderUsages.Set(key, &cowTraderUsage{
			windowStart:    now,
			usedUSD:        matchedUSD,
			lastDiscountAt: now,
			lastIsBuy:      isBuy,
		})
		return
	}
	u := v.(*cowTraderUsage)
	if cfg.CowTraderWindowSec > 0 {
		if now >= u.windowStart+cfg.CowTraderWindowSec {
			u.windowStart = now
			u.usedUSD = matchedUSD
		} else {
			u.usedUSD = satAdd64(u.usedUSD, matchedUSD)
		}
	}
	u.lastDiscountAt = now
	u.lastIsBuy = isBuy
}

func recordCowPairDiscount(marketID, pairKey string, now int64) {
	if pairKey == "" {
		return
	}
	v := cowPairLast.Get(marketID)
	if v == nil {
		cowPairLast.Set(marketID, &cowPairState{pairKey: pairKey, lastAt: now})
		return
	}
	st := v.(*cowPairState)
	st.pairKey = pairKey
	st.lastAt = now
}
