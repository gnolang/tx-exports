package flowrail

import (
	"strconv"
	"strings"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/nt/avl/v0"
)

var (
	streams             = avl.NewTree() // paddedID -> *Stream
	senderIndex         = avl.NewTree() // sender+"/"+paddedID -> uint64
	recipientIndex      = avl.NewTree() // recipient+"/"+paddedID -> uint64
	assetStreamIndex    = avl.NewTree() // assetKey+"|"+paddedID -> uint64
	epochRateDeltaIndex = avl.NewTree() // assetKey+"#"+paddedDay -> int64 (O(1) slope-delta daily continuous rate)
	epochDiscreteIndex  = avl.NewTree() // assetKey+"@"+paddedDay -> int64 (O(1) discrete cliff/tranche/residual unlock mass)
	assetAudits         = avl.NewTree() // assetKey -> *AssetAudit
	receiverHooks       = avl.NewTree() // realmAddr -> StreamReceiver (typed Go receiver hooks)
	statusCounts        [5]uint64       // O(1) incremental counts indexed by Status
	nextStreamID        uint64
	reentrancyLock      bool
)

func padEpochDay(day int64) string {
	if day < 0 {
		day = 0
	}
	raw := strconv.FormatInt(day, 10)
	if len(raw) >= 12 {
		return raw
	}
	return strings.Repeat("0", 12-len(raw)) + raw
}

func addTreeInt64(tree *avl.Tree, key string, delta int64) {
	if delta == 0 {
		return
	}
	var existing int64
	if v := tree.Get(key); v != nil {
		existing = v.(int64)
	}
	next := existing + delta
	if next == 0 {
		tree.Remove(key)
	} else {
		tree.Set(key, next)
	}
}

func rateDeltaKey(assetKey string, day int64) string {
	return assetKey + "#" + padEpochDay(day)
}

func discreteKey(assetKey string, day int64) string {
	return assetKey + "@" + padEpochDay(day)
}

func getDiscreteMass(assetKey string, day int64) int64 {
	if v := epochDiscreteIndex.Get(discreteKey(assetKey, day)); v != nil {
		return v.(int64)
	}
	return 0
}

// computeStreamEmissionDeltas decomposes a stream's locked custody into:
//  1. Slope-delta difference-array entries (`dailyRate` added at startDay, subtracted at endDay)
//     for continuous Linear & post-cliff Linear schedules — enabling true O(days) daily emission
//     prefix-sums independent of total stream count N.
//  2. Discrete unlock entries for exact Cliff lump sums, individual unwithdrawn Tranches
//     (matching unlocked vs gated tranches accurately, never misattributing out-of-order withdrawals),
//     exponential maturity, or residual rounding dust so total conservation holds strictly.
func computeStreamEmissionDeltas(s *Stream) (rateDeltas []EpochEntry, discrete []EpochEntry) {
	rem := s.RemainingLocked()
	if rem <= 0 {
		return nil, nil
	}
	if s.Status == StatusCanceled {
		return nil, []EpochEntry{{Day: s.CanceledAt / SecondsPerDay, Amount: rem}}
	}
	if s.Status == StatusPaused {
		// Frozen while paused: track custody mass on effective end day until resumed.
		endTs := s.Spec.End + s.Spec.TotalPaused
		return nil, []EpochEntry{{Day: endTs / SecondsPerDay, Amount: rem}}
	}

	switch s.Spec.Kind {
	case flowcurve.CurveTranche:
		// Attribute s.Withdrawn strictly to unlocked tranches in chronological order first,
		// so locked/unapproved earlier tranches NEVER get misattributed to later days.
		withdrawnLeft := s.Withdrawn
		for _, tr := range s.Spec.Tranches {
			trRem := tr.Amount
			if (!tr.RequireApproval || tr.Approved) && withdrawnLeft > 0 {
				if withdrawnLeft >= trRem {
					withdrawnLeft -= trRem
					trRem = 0
				} else {
					trRem -= withdrawnLeft
					withdrawnLeft = 0
				}
			}
			if trRem > 0 {
				discrete = append(discrete, EpochEntry{Day: tr.UnlockAt / SecondsPerDay, Amount: trRem})
			}
		}
		return nil, discrete

	case flowcurve.CurveLinear:
		startDay := (s.Spec.Start + s.Spec.TotalPaused) / SecondsPerDay
		endDay := (s.Spec.End + s.Spec.TotalPaused) / SecondsPerDay
		if endDay <= startDay {
			return nil, []EpochEntry{{Day: endDay, Amount: rem}}
		}
		days := endDay - startDay
		fullDailyRate := s.Spec.Deposit / days
		fullResidual := s.Spec.Deposit - fullDailyRate*days
		if fullDailyRate <= 0 {
			return nil, []EpochEntry{{Day: endDay, Amount: rem}}
		}
		// Consume s.Withdrawn strictly from the LEFT (startDay forward) so future daily
		// emission rates NEVER get thinned or pushed backward onto past days after a withdrawal!
		consumedDays := s.Withdrawn / fullDailyRate
		partialConsumed := s.Withdrawn % fullDailyRate
		remStartDay := startDay + consumedDays
		if remStartDay >= endDay {
			return nil, []EpochEntry{{Day: endDay, Amount: rem}}
		}
		slopeStart := remStartDay
		if partialConsumed > 0 {
			firstDayRem := fullDailyRate - partialConsumed
			if firstDayRem > rem {
				firstDayRem = rem
			}
			discrete = append(discrete, EpochEntry{Day: remStartDay, Amount: firstDayRem})
			slopeStart = remStartDay + 1
		}
		if slopeStart < endDay {
			rateDeltas = []EpochEntry{
				{Day: slopeStart, Amount: fullDailyRate},
				{Day: endDay, Amount: -fullDailyRate},
			}
		}
		// Exact conservation residual (accounts for fullResidual or any edge rounding)
		var indexed int64
		if slopeStart < endDay {
			indexed += fullDailyRate * (endDay - slopeStart)
		}
		for _, d := range discrete {
			indexed += d.Amount
		}
		if diff := rem - indexed; diff > 0 {
			discrete = append(discrete, EpochEntry{Day: endDay, Amount: diff})
		} else if fullResidual > 0 && diff == 0 {
			// already accounted for
		}
		return rateDeltas, discrete

	case flowcurve.CurveCliffLinear:
		cliffDay := (s.Spec.Cliff + s.Spec.TotalPaused) / SecondsPerDay
		endDay := (s.Spec.End + s.Spec.TotalPaused) / SecondsPerDay
		origCliffMass := s.Spec.CliffAmount
		if origCliffMass == 0 {
			origCliffMass = flowcurve.MulDiv(s.Spec.Deposit, s.Spec.Cliff-s.Spec.Start, s.Spec.End-s.Spec.Start)
		}
		origTailMass := s.Spec.Deposit - origCliffMass
		cliffMass := origCliffMass
		tailWithdrawn := int64(0)
		if s.Withdrawn >= cliffMass {
			tailWithdrawn = s.Withdrawn - cliffMass
			cliffMass = 0
		} else {
			cliffMass -= s.Withdrawn
		}
		if cliffMass > rem {
			cliffMass = rem
		}
		tailRem := rem - cliffMass
		if cliffMass > 0 {
			discrete = append(discrete, EpochEntry{Day: cliffDay, Amount: cliffMass})
		}
		if tailRem > 0 {
			if endDay <= cliffDay {
				discrete = append(discrete, EpochEntry{Day: endDay, Amount: tailRem})
			} else {
				days := endDay - cliffDay
				fullDailyRate := origTailMass / days
				if fullDailyRate <= 0 {
					discrete = append(discrete, EpochEntry{Day: endDay, Amount: tailRem})
				} else {
					consumedDays := tailWithdrawn / fullDailyRate
					partialConsumed := tailWithdrawn % fullDailyRate
					remStartDay := cliffDay + consumedDays
					if remStartDay >= endDay {
						discrete = append(discrete, EpochEntry{Day: endDay, Amount: tailRem})
					} else {
						slopeStart := remStartDay
						var tailIndexed int64
						if partialConsumed > 0 {
							firstRem := fullDailyRate - partialConsumed
							if firstRem > tailRem {
								firstRem = tailRem
							}
							discrete = append(discrete, EpochEntry{Day: remStartDay, Amount: firstRem})
							tailIndexed += firstRem
							slopeStart = remStartDay + 1
						}
						if slopeStart < endDay {
							rateDeltas = []EpochEntry{
								{Day: slopeStart, Amount: fullDailyRate},
								{Day: endDay, Amount: -fullDailyRate},
							}
							tailIndexed += fullDailyRate * (endDay - slopeStart)
						}
						if diff := tailRem - tailIndexed; diff > 0 {
							discrete = append(discrete, EpochEntry{Day: endDay, Amount: diff})
						}
					}
				}
			}
		}
		return rateDeltas, discrete

	default:
		// Exponential convex curves concentrate mass toward maturity.
		endTs := s.Spec.End + s.Spec.TotalPaused
		return nil, []EpochEntry{{Day: endTs / SecondsPerDay, Amount: rem}}
	}
}

// syncStreamEpochIndex updates both the O(1) slope-delta difference array and
// discrete unlock index atomically on every stream lifecycle change.
func syncStreamEpochIndex(s *Stream) {
	for _, old := range s.RateDeltaEntries {
		addTreeInt64(epochRateDeltaIndex, rateDeltaKey(s.AssetKey, old.Day), -old.Amount)
	}
	for _, old := range s.DiscreteEntries {
		addTreeInt64(epochDiscreteIndex, discreteKey(s.AssetKey, old.Day), -old.Amount)
	}
	rd, disc := computeStreamEmissionDeltas(s)
	for _, entry := range rd {
		addTreeInt64(epochRateDeltaIndex, rateDeltaKey(s.AssetKey, entry.Day), entry.Amount)
	}
	for _, entry := range disc {
		addTreeInt64(epochDiscreteIndex, discreteKey(s.AssetKey, entry.Day), entry.Amount)
	}
	s.RateDeltaEntries = rd
	s.DiscreteEntries = disc
}

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 20 {
		return raw
	}
	return strings.Repeat("0", 20-len(raw)) + raw
}

func indexKey(addr address, id uint64) string {
	return addr.String() + "/" + padID(id)
}

func assetIndexKey(assetKey string, id uint64) string {
	return assetKey + "|" + padID(id)
}

func mustGetStream(id uint64) *Stream {
	v := streams.Get(padID(id))
	if v == nil {
		panic("flowrail: stream not found")
	}
	return v.(*Stream)
}

func saveNewStream(s *Stream) {
	key := padID(s.ID)
	streams.Set(key, s)
	senderIndex.Set(indexKey(s.Sender, s.ID), s.ID)
	recipientIndex.Set(indexKey(s.Recipient, s.ID), s.ID)
	assetStreamIndex.Set(assetIndexKey(s.AssetKey, s.ID), s.ID)
	statusCounts[s.Status]++
	syncStreamEpochIndex(s)
}

// setStreamStatus maintains O(1) global status counters on every lifecycle change.
func setStreamStatus(s *Stream, next Status) {
	if s.Status == next {
		return
	}
	if statusCounts[s.Status] > 0 {
		statusCounts[s.Status]--
	}
	s.Status = next
	statusCounts[next]++
}

func reindexRecipient(s *Stream, oldRecipient, newRecipient address) {
	recipientIndex.Remove(indexKey(oldRecipient, s.ID))
	recipientIndex.Set(indexKey(newRecipient, s.ID), s.ID)
}

func getOrCreateAudit(assetKey, symbol string, decimals int) *AssetAudit {
	if v := assetAudits.Get(assetKey); v != nil {
		return v.(*AssetAudit)
	}
	a := &AssetAudit{
		AssetKey: assetKey,
		Symbol:   symbol,
		Decimals: decimals,
	}
	assetAudits.Set(assetKey, a)
	return a
}

func getAudit(assetKey string) *AssetAudit {
	if v := assetAudits.Get(assetKey); v != nil {
		return v.(*AssetAudit)
	}
	return nil
}

func listStreamIDsByPrefix(tree *avl.Tree, prefix string) []uint64 {
	start := prefix
	// Increment final separator byte ('/' 0x2f -> '0' 0x30, '|' 0x7c -> '}' 0x7d).
	last := prefix[len(prefix)-1]
	end := prefix[:len(prefix)-1] + string(byte(last+1))
	var ids []uint64
	tree.Iterate(start, end, func(_ string, val any) bool {
		ids = append(ids, val.(uint64))
		return false
	})
	return ids
}
