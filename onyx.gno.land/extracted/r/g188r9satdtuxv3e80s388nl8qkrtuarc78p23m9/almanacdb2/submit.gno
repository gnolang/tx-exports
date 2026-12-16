package almanacdb2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanactypes"
)

// Submit posts to a series. With corrects == 0 it posts an original first
// print; with corrects > 0 it posts a correction of the first print whose
// reading ID equals corrects. It returns the record ID and a status from
// almanactypes_v1 (StatusInserted, StatusDuplicate, StatusUnfunded);
// malformed requests abort.
//
// A first print is the first successful chain write for an exact
// (seriesID, observation UTC Unix second) pair; chain execution order
// breaks ties. Corrections append claims about a first print; they never
// replace it or change a settlement.
func Submit(cur realm, id string, obs, value int64, sourceRef, sourceSHA string, corrects int64) (int64, int) {
	return submit(cur, id, obs, value, sourceRef, sourceSHA, corrects, false)
}

// SubmitVolunteer is the willing-keeper path: it permits an unpaid write
// when the series cannot pay. It pays the same fixed reimbursement as
// Submit when funds are available.
func SubmitVolunteer(cur realm, id string, obs, value int64, sourceRef, sourceSHA string, corrects int64) (int64, int) {
	return submit(cur, id, obs, value, sourceRef, sourceSHA, corrects, true)
}

func submit(cur realm, id string, obs, value int64, sourceRef, sourceSHA string, corrects int64, volunteer bool) (int64, int) {
	// Direct caller, zero attached value, well-formed request.
	if !cur.Previous().IsUserCall() {
		panic("almanac: Submit requires a direct user call")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("almanac: Submit accepts no attached coins")
	}
	if obs <= 0 {
		panic("almanac: obs must be positive")
	}
	if corrects < 0 {
		panic("almanac: corrects must be >= 0")
	}
	s, ok := getSeries(id)
	if !ok {
		panic("almanac: unknown series")
	}
	// First-print race fix: only the series Creator (who funded the
	// registration deposit) may submit originals or corrections. A
	// permissionless Submit let anyone race the keeper, poison the
	// canonical first print forever, and collect the stipend. V1 is
	// single-keeper per series; multi-keeper needs bonded submitters
	// with a challenge window (future work, documented).
	if cur.Previous().Address() != s.Creator {
		panic("almanac: only the series creator may submit")
	}
	if isClosed(id) {
		panic("almanac: series is closed")
	}

	now := time.Now().Unix() // deterministic block time
	if obs > now {
		panic("almanac: observation is in the future")
	}
	if almanactypes_v1.CheckPeriod(obs, s.Spec.PeriodSec) {
		panic("almanac: observation violates the series period")
	}
	// Validate value/ref/SHA before any new write.
	if reason := almanactypes_v1.CheckReadingPayload(value, sourceRef, sourceSHA, s.Spec.RangeMin, s.Spec.RangeMax); reason != "" {
		panic("almanac: Submit: " + reason)
	}

	if corrects == 0 {
		return submitOriginal(cur, &s, id, obs, value, sourceRef, sourceSHA, now, volunteer)
	}
	return submitCorrection(cur, &s, id, obs, value, sourceRef, sourceSHA, corrects, now, volunteer)
}

// submitOriginal handles corrects == 0. Check order follows the handoff:
// duplicate lookup first (a duplicate needs no write and no funding), then
// maximum age, then the funding gate, then the write.
func submitOriginal(cur realm, s *almanactypes_v1.Series, id string, obs, value int64, sourceRef, sourceSHA string, now int64, volunteer bool) (int64, int) {
	okey := almanactypes_v1.KeyOriginal(id, obs)
	if journal.Has(okey) {
		// Duplicate: return the existing ID even for a conflicting
		// value, without mutation or reimbursement.
		rid, ok := journal.Get(okey).(int64)
		if !ok {
			panic("almanac: corrupt original index")
		}
		return rid, almanactypes_v1.StatusDuplicate
	}
	if now-obs > s.Spec.MaxAgeSec {
		panic("almanac: observation older than the series maximum age")
	}
	// Funding gate: ordinary Submit refuses to write when the series
	// cannot pay the fixed stipend; SubmitVolunteer writes anyway.
	payable := canReimburse(*s)
	if !volunteer && !payable {
		return 0, almanactypes_v1.StatusUnfunded
	}
	rid := insertOriginal(s, obs, value, sourceRef, sourceSHA, now)
	if payable {
		reimburse(cur, s, cur.Previous().Address())
	}
	return rid, almanactypes_v1.StatusInserted
}

// submitCorrection handles corrects > 0. No reimbursement is ever paid on
// this path. The funding gate applies here too: Submit is the paid
// posting surface and stops when the series cannot pay; SubmitVolunteer
// does not. (Draft ambiguity — branch 2 of the handoff does not restate
// the gate; see build report.)
func submitCorrection(cur realm, s *almanactypes_v1.Series, id string, obs, value int64, sourceRef, sourceSHA string, corrects, now int64, volunteer bool) (int64, int) {
	// Require the O entry at the supplied series/time to equal corrects.
	// O only ever holds original IDs, so a correction-of-a-correction or
	// a reference to another timestamp/series fails here.
	ov := journal.Get(almanactypes_v1.KeyOriginal(id, obs))
	if ov == nil {
		panic("almanac: no first print at that key")
	}
	origID, ok := ov.(int64)
	if !ok {
		panic("almanac: corrupt original index")
	}
	if origID != corrects {
		panic("almanac: corrects must equal the first print's reading ID")
	}
	orig, ok := getReading(origID)
	if !ok {
		panic("almanac: corrupt state: first print record missing")
	}
	// Reject a payload identical to the original.
	if value == orig.Value && sourceRef == orig.SourceRef && sourceSHA == orig.SourceSHA {
		panic("almanac: correction identical to the original")
	}
	// Scan existing corrections: a replay of an identical correction
	// payload returns Duplicate and that correction's ID; count the
	// distinct corrections for the cap.
	start, end := almanactypes_v1.CorrectionScanRange(id, obs)
	count := int64(0)
	dupID := int64(0)
	journal.Iterate(start, end, func(key string, val any) bool {
		count++
		if dupID != 0 {
			return false
		}
		cid, isID := val.(int64)
		if !isID {
			return false
		}
		r, hasRecord := getReading(cid)
		if hasRecord && r.Value == value && r.SourceRef == sourceRef && r.SourceSHA == sourceSHA {
			dupID = cid
		}
		return false
	})
	if dupID != 0 {
		return dupID, almanactypes_v1.StatusDuplicate
	}
	if count >= int64(almanactypes_v1.MaxCorrections) {
		panic("almanac: correction cap reached (max 3 distinct corrections)")
	}
	// Funding gate (see function comment).
	payable := canReimburse(*s)
	if !volunteer && !payable {
		return 0, almanactypes_v1.StatusUnfunded
	}
	rid := insertCorrection(s, obs, value, sourceRef, sourceSHA, origID, now)
	return rid, almanactypes_v1.StatusInserted
}

// insertOriginal appends J, O and S, advances the counters and updates
// LatestTime only if obs is greater.
func insertOriginal(s *almanactypes_v1.Series, obs, value int64, sourceRef, sourceSHA string, now int64) int64 {
	r := almanactypes_v1.Reading{
		ID:        globalNextID,
		SeriesID:  s.Spec.ID,
		Time:      obs,
		Value:     value,
		SourceRef: sourceRef,
		SourceSHA: sourceSHA,
		PostedAt:  now,
		Anchor:    runtime.ChainHeight(),
		Corrects:  0,
	}
	globalNextID++
	saveReading(r)
	journal.Set(almanactypes_v1.KeyOriginal(s.Spec.ID, obs), r.ID)
	ordinal := s.Next
	journal.Set(almanactypes_v1.KeyOrdinal(s.Spec.ID, ordinal), r.ID)
	s.Next++
	if obs > s.LatestTime {
		s.LatestTime = obs
	}
	saveSeries(*s)
	return r.ID
}

// insertCorrection appends J, C and S and advances the counters; it
// preserves O and LatestTime. No reimbursement.
func insertCorrection(s *almanactypes_v1.Series, obs, value int64, sourceRef, sourceSHA string, origID, now int64) int64 {
	r := almanactypes_v1.Reading{
		ID:        globalNextID,
		SeriesID:  s.Spec.ID,
		Time:      obs,
		Value:     value,
		SourceRef: sourceRef,
		SourceSHA: sourceSHA,
		PostedAt:  now,
		Anchor:    runtime.ChainHeight(),
		Corrects:  origID,
	}
	globalNextID++
	saveReading(r)
	journal.Set(almanactypes_v1.KeyCorrection(s.Spec.ID, obs, r.ID), r.ID)
	ordinal := s.Next
	journal.Set(almanactypes_v1.KeyOrdinal(s.Spec.ID, ordinal), r.ID)
	s.Next++
	saveSeries(*s)
	return r.ID
}

// reimburse privately pays the fixed stipend to the keeper who posted the
// original. It runs only during a successful insertion of an original.
// Claimed is incremented before the send; a bank failure aborts the whole
// transaction. Duplicate and correction paths never reach it.
func reimburse(cur realm, s *almanactypes_v1.Series, keeper address) {
	s.Claimed += almanactypes_v1.ReimbursementStipend
	totalClaimed += almanactypes_v1.ReimbursementStipend
	saveSeries(*s)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), keeper,
		chain.NewCoins(chain.NewCoin(almanactypes_v1.DenomUgnot, almanactypes_v1.ReimbursementStipend)))
}
