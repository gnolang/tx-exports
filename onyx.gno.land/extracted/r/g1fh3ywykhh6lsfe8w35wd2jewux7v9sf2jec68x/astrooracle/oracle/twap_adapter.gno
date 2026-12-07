package oracle

import (
	"chain"
	"strconv"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types"
)

// TWAPSource abstracts an on-chain DEX TWAP provider (such as a GnoSwap CLMM pool adapter).
type TWAPSource interface {
	GetTWAP(feedID string, windowSec int64) (price uint64, ok bool)
}

type twapBinding struct {
	source     TWAPSource
	windowSec  int64
	maxDiffBps uint64
}

// SetTWAPSource binds an on-chain TWAP cross-check guard to a registered feed.
func SetTWAPSource(cur realm, feedID string, src TWAPSource, windowSec int64, maxDiffBps uint64) {
	assertAdmin(cur)
	if _, ok := feeds[feedID]; !ok {
		panic(ErrFeedNotFound)
	}
	if src == nil || windowSec <= 0 || maxDiffBps == 0 {
		panic(ErrInvalidFeedConfig)
	}
	twapBindings[feedID] = &twapBinding{
		source:     src,
		windowSec:  windowSec,
		maxDiffBps: maxDiffBps,
	}
	chain.Emit("TWAPSourceSet", "feed_id", feedID, "window_sec", strconv.FormatInt(windowSec, 10))
}

// ClearTWAPSource removes the TWAP sanity binding for feedID.
func ClearTWAPSource(cur realm, feedID string) {
	assertAdmin(cur)
	delete(twapBindings, feedID)
	chain.Emit("TWAPSourceCleared", "feed_id", feedID)
}

func checkTWAPSanity(feedID string, candidatePrice uint64) error {
	binding, ok := twapBindings[feedID]
	if !ok || binding == nil || binding.source == nil || binding.maxDiffBps == 0 {
		return nil
	}
	twapPrice, hasTWAP := binding.source.GetTWAP(feedID, binding.windowSec)
	if !hasTWAP || twapPrice == 0 {
		return nil
	}
	if types.DeviationBps(twapPrice, candidatePrice) > binding.maxDiffBps {
		return ErrTWAPDivergence
	}
	return nil
}
