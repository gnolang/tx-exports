package lastcall

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Read-only getters for keepers, bots, verifiers and other realms.

// CurrentTick returns the index of the last bell (0 before the first one).
func CurrentTick() int64 { return currentTick }

// NextTickHeight returns the first block height at which Tick is accepted.
func NextTickHeight() int64 { return nextTickHeight() }

// LastReveal returns the hex preimage revealed by the last bell (the anchor
// before the first one).
func LastReveal() string { return lastReveal }

// Anchor returns r0, the commitment to the whole price path.
func Anchor() string { return anchor }

// PriceMicro returns the current ALE price in micro-ALE.
func PriceMicro() int64 { return priceMicro }

// Quote returns the house ask and bid of one contract, in ugnot. ok is false
// for an unknown or expired series.
func Quote(seriesID string) (ask, bid int64, ok bool) {
	s := getSeries(seriesID)
	if s == nil || !isTradable(s) {
		return 0, 0, false
	}
	ask, bid = quote(s)
	return ask, bid, true
}

// TradableSeries returns the ids of every series that can be traded now,
// comma-separated, soonest expiry first.
func TradableSeries() string {
	var ids []string
	byExpiry.Iterate(padTick(currentTick+1), "", func(_ string, v any) bool {
		v.(*avl.Tree).Iterate("", "", func(id string, _ any) bool {
			ids = append(ids, id)
			return false
		})
		return false
	})
	return strings.Join(ids, ",")
}

// History returns the tick records from..to (inclusive), one per line:
// "index height reveal priceMicro". At most 500 records per call.
func History(from, to int64) string {
	if from < 1 {
		from = 1
	}
	if to > from+499 {
		to = from + 499
	}
	var b strings.Builder
	history.Iterate(padTick(from), padTick(to+1), func(_ string, v any) bool {
		r := v.(TickRecord)
		b.WriteString(ufmt.Sprintf("%d %d %s %d\n", r.Index, r.Height, r.Reveal, r.PriceMicro))
		return false
	})
	return b.String()
}
