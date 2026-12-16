package almanacdb2

import (
	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// Fund reports a series' funding state. available is the authoritative
// spendable amount: the realm's banker balance net of other series'
// reserves (the series' own reserves plus the unallocated surplus).
func Fund(id string) (deposit, paid, claimed, available int64, ok bool) {
	s, ok := getSeries(id)
	if !ok {
		return 0, 0, 0, 0, false
	}
	return s.Deposit, s.Paid, s.Claimed, spendableFor(s), true
}

// GetSeriesRules returns the immutable series rules.
func GetSeriesRules(id string) (decimal, rangeMin, rangeMax, periodSec, maxAgeSec int64, ok bool) {
	s, ok := getSeries(id)
	if !ok {
		return 0, 0, 0, 0, 0, false
	}
	return s.Spec.Decimal, s.Spec.RangeMin, s.Spec.RangeMax, s.Spec.PeriodSec, s.Spec.MaxAgeSec, true
}

// GetCanonical returns only the first print's record for the exact key.
// Corrections never enter this path.
func GetCanonical(id string, obs int64) (value, anchor, recordID int64, ok bool) {
	return getCanonicalCore(id, obs)
}

// getCanonicalCore is the shared canonical read used by GetCanonical and
// SettleRead.
func getCanonicalCore(id string, obs int64) (value, anchor, recordID int64, ok bool) {
	if obs <= 0 {
		return 0, 0, 0, false
	}
	v := journal.Get(almanactypes_v1.KeyOriginal(id, obs))
	if v == nil {
		return 0, 0, 0, false
	}
	rid, isID := v.(int64)
	if !isID {
		return 0, 0, 0, false
	}
	r, hasRecord := getReading(rid)
	if !hasRecord {
		return 0, 0, 0, false
	}
	return r.Value, r.Anchor, r.ID, true
}

// GetLatest uses the greatest valid canonical observation time, so late
// backfills and newer correction writes do not move it.
func GetLatest(id string) (obs, value, anchor, recordID int64, ok bool) {
	s, ok := getSeries(id)
	if !ok || s.LatestTime <= 0 {
		return 0, 0, 0, 0, false
	}
	value, anchor, recordID, ok = getCanonicalCore(id, s.LatestTime)
	if !ok {
		return 0, 0, 0, 0, false
	}
	return s.LatestTime, value, anchor, recordID, true
}

// Corrections returns the first correction ID strictly greater than
// afterID for the exact key (0 starts). Absent or exhausted returns
// ok=false and zero scalars. corrects is the corrected first print's
// reading ID (lineage).
func Corrections(id string, obs, afterID int64) (value, anchor, recordID, corrects int64, ok bool) {
	if obs <= 0 || afterID < 0 {
		return 0, 0, 0, 0, false
	}
	start, end := almanactypes_v1.CorrectionCursorRange(id, obs, afterID)
	cursor := almanactypes_v1.CursorKey(id, obs, afterID)
	foundID := int64(0)
	journal.Iterate(start, end, func(key string, val any) bool {
		if key == cursor {
			return false // skip the cursor itself; IDs are nonzero so afterID=0 never matches
		}
		cid, isID := val.(int64)
		if !isID {
			return false
		}
		foundID = cid
		return true // stop: first correction strictly greater than the cursor
	})
	if foundID == 0 {
		return 0, 0, 0, 0, false
	}
	r, hasRecord := getReading(foundID)
	if !hasRecord {
		return 0, 0, 0, 0, false
	}
	return r.Value, r.Anchor, r.ID, r.Corrects, true
}

// LatestCorrections applies the same cursor to the observation currently
// returned by GetLatest. Clients that need stable pagination pin the time
// and call Corrections instead.
func LatestCorrections(id string, afterID int64) (obs, value, anchor, recordID, corrects int64, ok bool) {
	latestObs, _, _, _, ok := GetLatest(id)
	if !ok {
		return 0, 0, 0, 0, 0, false
	}
	value, anchor, recordID, corrects, ok = Corrections(id, latestObs, afterID)
	if !ok {
		return 0, 0, 0, 0, 0, false
	}
	return latestObs, value, anchor, recordID, corrects, true
}
