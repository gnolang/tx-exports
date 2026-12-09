// Package chest is the pure scoring package for Tavern Chest.
//
// It holds all the math and never touches coins, so another realm can
// import it as a ranking engine. No realm state, no bank calls, no time:
// every function is a pure function of its arguments.
//
// Scoring rules (Tavern Chest Project Plan, Dec 9 2026):
//   - A rubric is 1-5 criteria, each scored 0-10, weights summing to 100.
//   - A judge's raw score for an entry is the weighted sum divided by 10,
//     which gives 0 to 100.
//   - Normalisation removes harsh/lenient bias. For judge j, m_j is the
//     mean of j's raw scores and M is the mean across all judges:
//     adjusted = clamp(raw - m_j + M, 0, 100).
//     All normalisation math is integer, at x100 fixed point: a raw score
//     of 87 becomes 8700, and an adjusted score of 8742 means 87.42.
//   - An entry's score is the average adjusted score from judges who
//     revealed and did not recuse. Fewer than 2 such judges: unranked.
//   - Ties go to the higher score on the first criterion, then to the
//     earlier submission.
//   - A prize can be split into tranches, default 25% / 25% / 50%.
//   - The commit hash is sha256 of the entry ID, the scores, the reason
//     and the salt, joined in a fixed order.
//
// Gno API note (v1.8): crypto/sha256 exposes only Sum256 (no streaming
// New/Write), so CommitHash builds the preimage as one byte slice first.
package chest

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
)

// MaxCriteria bounds the rubric: no competition can have more criteria.
const MaxCriteria = 5

// MaxPrizeRanks bounds the prize table: no competition pays more ranks.
const MaxPrizeRanks = 5

// Missing marks an absent score in a raw/adjusted matrix: a judge who
// recused, never committed, or committed but never revealed.
const Missing = -1

// Criterion is one scored dimension of the rubric. Weight is in points;
// all weights in a rubric must sum to 100.
type Criterion struct {
	Name   string
	Weight int64
}

// Rubric is the weighted scoring sheet for a competition.
type Rubric struct {
	Criteria []Criterion
}

// ValidateRubric checks a rubric: 1-MaxCriteria criteria, non-empty
// names, each weight > 0, weights summing to exactly 100.
func ValidateRubric(r Rubric) error {
	if len(r.Criteria) < 1 || len(r.Criteria) > MaxCriteria {
		return errors.New("rubric needs 1-5 criteria")
	}
	var sum int64
	for _, c := range r.Criteria {
		if c.Name == "" {
			return errors.New("criterion name must not be empty")
		}
		if c.Weight <= 0 {
			return errors.New("criterion weight must be > 0")
		}
		sum += c.Weight
	}
	if sum != 100 {
		return errors.New("criterion weights must sum to 100")
	}
	return nil
}

// WeightedTotal is a judge's raw score for an entry: the weighted sum of
// the per-criterion scores (each 0-10) divided by 10, giving 0 to 100.
// Scores must have exactly one value per criterion, each 0-10.
func WeightedTotal(scores []int64, r Rubric) (int64, error) {
	if len(scores) != len(r.Criteria) {
		return 0, errors.New("scores must match the rubric criteria")
	}
	var total int64
	for i, s := range scores {
		if s < 0 || s > 10 {
			return 0, errors.New("each score must be 0-10")
		}
		total += s * r.Criteria[i].Weight
	}
	return total / 10, nil
}

// CommitHash is the commit-reveal hash: sha256 hex of the entry ID, the
// scores (comma-separated), the reason and the salt, joined with "|"
// in that fixed order. The realm recomputes it on reveal and rejects
// any reveal that does not match the stored commit.
func CommitHash(entryID string, scores []int64, reason string, salt string) string {
	pre := entryID + "|"
	for i, s := range scores {
		if i > 0 {
			pre += ","
		}
		pre += strconv.FormatInt(s, 10)
	}
	pre += "|" + reason + "|" + salt
	sum := sha256.Sum256([]byte(pre))
	return hex.EncodeToString(sum[:])
}

// Normalise removes harsh/lenient bias across judges. raws is indexed
// [judge][entry]; each value is a raw score 0-100, or Missing (-1) for a
// judge who recused, never committed, or never revealed for that entry.
// It returns the same shape, with adjusted scores in x100 fixed point
// (0-10000, where 8742 means 87.42), or Missing where the input was
// Missing. A judge who revealed for only one entry has that entry's
// adjusted score equal to the global mean, by construction.
func Normalise(raws [][]int64) [][]int64 {
	out := make([][]int64, len(raws))
	var grandSum int64
	var grandCount int64
	means := make([]int64, len(raws)) // judge means, x100
	counts := make([]int64, len(raws))
	for j, row := range raws {
		var sum int64
		var n int64
		for _, v := range row {
			if v == Missing {
				continue
			}
			sum += v
			n++
		}
		counts[j] = n
		if n > 0 {
			means[j] = sum * 100 / n
		}
		grandSum += sum
		grandCount += n
	}
	var globalMean int64 // M, x100
	if grandCount > 0 {
		globalMean = grandSum * 100 / grandCount
	}
	for j, row := range raws {
		out[j] = make([]int64, len(row))
		for e, v := range row {
			if v == Missing || counts[j] == 0 {
				out[j][e] = Missing
				continue
			}
			adj := v*100 - means[j] + globalMean
			if adj < 0 {
				adj = 0
			}
			if adj > 10000 {
				adj = 10000
			}
			out[j][e] = adj
		}
	}
	return out
}

// EntryScore averages one entry's adjusted scores (x100) across judges,
// skipping Missing. It returns the score in hundredths (8742 = 87.42)
// and the number of judges counted. Fewer than 2 judges means the entry
// is unranked: the caller must treat count < 2 as unranked, not as a 0.
func EntryScore(adjusted []int64) (score100 int64, count int) {
	var sum int64
	var n int
	for _, v := range adjusted {
		if v == Missing {
			continue
		}
		sum += v
		n++
	}
	if n == 0 {
		return Missing, 0
	}
	return sum / int64(n), n
}

// RankedEntry is one entry's finalised scoring, for ranking.
type RankedEntry struct {
	EntryID      string
	Score100     int64 // average adjusted score, x100; Missing (-1) = unranked
	FirstCrit100 int64 // average first-criterion score, x100; Missing if none
	SubmittedAt  int64 // block height of submission
}

// RankEntries sorts entries for the prize table: highest Score100 first;
// ties go to the higher FirstCrit100, then to the earlier submission,
// then to the lower EntryID for determinism. Unranked entries
// (Score100 == Missing) sort last, in submission order. The input slice
// is not modified.
func RankEntries(entries []RankedEntry) []RankedEntry {
	out := make([]RankedEntry, len(entries))
	copy(out, entries)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && rankAbove(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// rankAbove reports whether a ranks above b.
func rankAbove(a, b RankedEntry) bool {
	aRanked := a.Score100 != Missing
	bRanked := b.Score100 != Missing
	if aRanked != bRanked {
		return aRanked // a ranked entry always beats an unranked one
	}
	if !aRanked {
		// Both unranked: submission order, then ID.
		if a.SubmittedAt != b.SubmittedAt {
			return a.SubmittedAt < b.SubmittedAt
		}
		return a.EntryID < b.EntryID
	}
	if a.Score100 != b.Score100 {
		return a.Score100 > b.Score100
	}
	if a.FirstCrit100 != b.FirstCrit100 {
		return a.FirstCrit100 > b.FirstCrit100
	}
	if a.SubmittedAt != b.SubmittedAt {
		return a.SubmittedAt < b.SubmittedAt
	}
	return a.EntryID < b.EntryID
}

// ValidatePrizeTable checks a prize table: 1-MaxPrizeRanks ranks, each
// amount > 0, amounts summing to exactly the locked total.
func ValidatePrizeTable(table []int64, total int64) error {
	if len(table) < 1 || len(table) > MaxPrizeRanks {
		return errors.New("prize table needs 1-5 ranks")
	}
	var sum int64
	for _, amt := range table {
		if amt <= 0 {
			return errors.New("each prize amount must be > 0")
		}
		sum += amt
	}
	if sum != total {
		return errors.New("prize table must sum to the locked total")
	}
	return nil
}

// TrancheAmounts splits a prize into the default tranches: 25% upfront,
// 25% at checkpoint 1, 50% at checkpoint 2. Any rounding remainder goes
// to the last tranche, so the three amounts always sum to the prize.
func TrancheAmounts(prize int64) [3]int64 {
	t0 := prize * 25 / 100
	t1 := prize * 25 / 100
	t2 := prize - t0 - t1
	return [3]int64{t0, t1, t2}
}
