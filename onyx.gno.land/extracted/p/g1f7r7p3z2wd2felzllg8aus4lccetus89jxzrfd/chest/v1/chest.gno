// Package chest is the scoring engine behind Tavern Chest.
//
// It holds every piece of math a judged prize competition needs and never
// touches coins, so any realm can import it: rubric validation, weighted
// totals, judge normalisation, ranking with tie-breaks, the prize-tranche
// split and the commit-reveal hash.
//
// All arithmetic is integer, in fixed point with Scale = 100 (so a score of
// 73.25 is stored as 7325). Divisions round down.
package chest

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"strings"
)

const (
	// Scale is the fixed-point factor used for every score.
	Scale = 100
	// MaxScore is the highest score a judge can give on one criterion.
	MaxScore = 10
	// TotalWeight is what the rubric weights must add up to.
	TotalWeight = 100
	// MaxRaw is the highest raw or adjusted score, 100.00 in fixed point.
	MaxRaw int64 = 100 * Scale
	// MaxCriteria bounds the rubric size.
	MaxCriteria = 6
	// MaxCriterionName bounds a criterion name, in bytes.
	MaxCriterionName = 40
	// MinJudgesPerEntry is how many valid score sheets an entry needs to be
	// ranked.
	MinJudgesPerEntry = 2

	// Tranche shares of a prize, in percent: 25% upfront, 25% at checkpoint
	// 1, and the rest (50%) at checkpoint 2.
	UpfrontPct       = 25
	CheckpointOnePct = 25

	hashDomain = "tavernchest/v1"
)

var (
	ErrRubricSize    = errors.New("rubric needs 1 to 6 criteria")
	ErrRubricWeights = errors.New("rubric weights must be positive and add up to 100")
	ErrRubricName    = errors.New("criterion names must be 1 to 40 characters, unique, with no comma or line break")
	ErrScoreCount    = errors.New("one score per criterion is required")
	ErrScoreRange    = errors.New("each score must be a whole number from 0 to 10")
)

// Criterion is one line of a rubric.
type Criterion struct {
	Name   string
	Weight int
}

// Rubric is an ordered list of criteria. The first criterion is the first
// tie-breaker.
type Rubric []Criterion

// ParseRubric builds a rubric from comma-separated names and weights, for
// example "Clarity,Setup,Design" and "40,30,30".
func ParseRubric(names, weights string) (Rubric, error) {
	ns := splitList(names)
	ws := splitList(weights)
	if len(ns) != len(ws) {
		return nil, errors.New("rubric needs one weight per criterion")
	}
	r := make(Rubric, len(ns))
	for i := range ns {
		w, err := strconv.Atoi(ws[i])
		if err != nil {
			return nil, ErrRubricWeights
		}
		r[i] = Criterion{Name: ns[i], Weight: w}
	}
	if err := r.Validate(); err != nil {
		return nil, err
	}
	return r, nil
}

// Validate checks the rubric's size, names and weights.
func (r Rubric) Validate() error {
	if len(r) < 1 || len(r) > MaxCriteria {
		return ErrRubricSize
	}
	sum := 0
	seen := map[string]bool{}
	for _, c := range r {
		if c.Weight <= 0 || c.Weight > TotalWeight {
			return ErrRubricWeights
		}
		sum += c.Weight
		if c.Name == "" || len(c.Name) > MaxCriterionName ||
			strings.ContainsAny(c.Name, ",\n\r") || seen[c.Name] {
			return ErrRubricName
		}
		seen[c.Name] = true
	}
	if sum != TotalWeight {
		return ErrRubricWeights
	}
	return nil
}

// ParseScores reads comma-separated scores, for example "8,7,9", and checks
// them against the rubric.
func (r Rubric) ParseScores(csv string) ([]int, error) {
	parts := splitList(csv)
	scores := make([]int, len(parts))
	for i, p := range parts {
		v, err := strconv.Atoi(p)
		if err != nil {
			return nil, ErrScoreRange
		}
		scores[i] = v
	}
	if err := r.ValidateScores(scores); err != nil {
		return nil, err
	}
	return scores, nil
}

// ValidateScores checks one judge's scores for one entry.
func (r Rubric) ValidateScores(scores []int) error {
	if len(scores) != len(r) {
		return ErrScoreCount
	}
	for _, s := range scores {
		if s < 0 || s > MaxScore {
			return ErrScoreRange
		}
	}
	return nil
}

// Raw returns a judge's weighted score for one entry, from 0 to 100, in
// fixed point (0 to 10000). It is the weighted sum divided by 10, which is
// exact at Scale 100: sum(w*s)/10*100 = sum(w*s)*10.
// The scores must already be valid for this rubric.
func (r Rubric) Raw(scores []int) int64 {
	var sum int64
	for i, c := range r {
		sum += int64(c.Weight) * int64(scores[i])
	}
	return sum * 10
}

// Sheet is one judge's revealed, non-recused scores for one entry.
type Sheet struct {
	Judge string // judge address
	Entry int    // entry ID; IDs grow in submission order
	Raw   int64  // weighted score in fixed point, 0 to 10000
	First int    // score on the first criterion, 0 to 10
}

// JudgeStat describes one judge's normalisation.
type JudgeStat struct {
	Judge  string
	Count  int   // sheets the judge revealed
	Mean   int64 // m_j: mean of the judge's raw scores
	Offset int64 // M - m_j: what normalisation adds to each of the judge's scores
}

// Normalize removes harsh and lenient bias between judges.
//
// For judge j, m_j is the mean of j's raw scores, and M is the mean of the
// judge means (each judge who revealed at least once counts once). Each
// sheet's adjusted score is min(100, max(0, raw - m_j + M)).
//
// It returns the adjusted score for each sheet (same order as sheets), the
// per-judge stats in order of first appearance, and M.
func Normalize(sheets []Sheet) (adjusted []int64, stats []JudgeStat, grand int64) {
	idx := map[string]int{}
	sums := []int64{}
	for _, s := range sheets {
		i, ok := idx[s.Judge]
		if !ok {
			i = len(stats)
			idx[s.Judge] = i
			stats = append(stats, JudgeStat{Judge: s.Judge})
			sums = append(sums, 0)
		}
		stats[i].Count++
		sums[i] += s.Raw
	}
	if len(stats) == 0 {
		return nil, nil, 0
	}
	var meanSum int64
	for i := range stats {
		stats[i].Mean = sums[i] / int64(stats[i].Count)
		meanSum += stats[i].Mean
	}
	grand = meanSum / int64(len(stats))
	for i := range stats {
		stats[i].Offset = grand - stats[i].Mean
	}
	adjusted = make([]int64, len(sheets))
	for k, s := range sheets {
		adjusted[k] = clamp(s.Raw+stats[idx[s.Judge]].Offset, 0, MaxRaw)
	}
	return adjusted, stats, grand
}

// Result is one entry's final standing.
type Result struct {
	Entry  int
	Judges int   // valid sheets counted
	Score  int64 // mean adjusted score, fixed point
	First  int64 // mean first-criterion score, fixed point (0 to 1000)
	Ranked bool  // false when fewer than MinJudgesPerEntry sheets count
	Rank   int   // 1-based; 0 when unranked
}

// Rank scores and orders the entries.
//
// entries lists every entry ID. sheets and adjusted come from Normalize.
// Ranked entries come first, ordered by score (higher first), then by the
// first criterion (higher first), then by entry ID (earlier submission
// first). Unranked entries follow in entry ID order.
func Rank(entries []int, sheets []Sheet, adjusted []int64) []Result {
	res := make([]Result, len(entries))
	pos := map[int]int{}
	for i, e := range entries {
		res[i] = Result{Entry: e}
		pos[e] = i
	}
	sumAdj := make([]int64, len(entries))
	sumFirst := make([]int64, len(entries))
	for k, s := range sheets {
		i, ok := pos[s.Entry]
		if !ok {
			continue
		}
		res[i].Judges++
		sumAdj[i] += adjusted[k]
		sumFirst[i] += int64(s.First) * Scale
	}
	for i := range res {
		if res[i].Judges >= MinJudgesPerEntry {
			res[i].Ranked = true
			res[i].Score = sumAdj[i] / int64(res[i].Judges)
			res[i].First = sumFirst[i] / int64(res[i].Judges)
		} else if res[i].Judges > 0 {
			res[i].Score = sumAdj[i] / int64(res[i].Judges)
			res[i].First = sumFirst[i] / int64(res[i].Judges)
		}
	}
	// Insertion sort: lists are small and bounded, and it is stable.
	for i := 1; i < len(res); i++ {
		for j := i; j > 0 && before(res[j], res[j-1]); j-- {
			res[j], res[j-1] = res[j-1], res[j]
		}
	}
	rank := 0
	for i := range res {
		if res[i].Ranked {
			rank++
			res[i].Rank = rank
		}
	}
	return res
}

// before reports whether a ranks ahead of b.
func before(a, b Result) bool {
	if a.Ranked != b.Ranked {
		return a.Ranked
	}
	if !a.Ranked {
		return a.Entry < b.Entry
	}
	if a.Score != b.Score {
		return a.Score > b.Score
	}
	if a.First != b.First {
		return a.First > b.First
	}
	return a.Entry < b.Entry
}

// Split divides a prize into its upfront part and its two checkpoint
// tranches. With tranches off, the whole prize is upfront. The parts always
// add up to amount.
func Split(amount int64, tranches bool) (upfront, checkpoint1, checkpoint2 int64) {
	if !tranches {
		return amount, 0, 0
	}
	upfront = amount * UpfrontPct / 100
	checkpoint1 = amount * CheckpointOnePct / 100
	checkpoint2 = amount - upfront - checkpoint1
	return
}

// CommitHash is the value a judge commits before revealing. It is the hex
// sha256 of the entry ID, the scores, the reason and the salt, in that
// fixed order. The reason is length-prefixed so no choice of reason or salt
// can make two different reveals hash the same.
func CommitHash(entry int, scores []int, reason, salt string) string {
	var b strings.Builder
	b.WriteString(hashDomain)
	b.WriteString("\n")
	b.WriteString(strconv.Itoa(entry))
	b.WriteString("\n")
	for i, s := range scores {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Itoa(s))
	}
	b.WriteString("\n")
	b.WriteString(strconv.Itoa(len(reason)))
	b.WriteString(":")
	b.WriteString(reason)
	b.WriteString("\n")
	b.WriteString(salt)
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

// FormatScore prints a fixed-point score with two decimals, e.g. 7325 as
// "73.25".
func FormatScore(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	frac := v % Scale
	s := strconv.FormatInt(v/Scale, 10) + "."
	if frac < 10 {
		s += "0"
	}
	s += strconv.FormatInt(frac, 10)
	if neg {
		return "-" + s
	}
	return s
}

func splitList(s string) []string {
	s = strings.TrimSpace(s)
	if s == "" {
		return []string{}
	}
	parts := strings.Split(s, ",")
	for i := range parts {
		parts[i] = strings.TrimSpace(parts[i])
	}
	return parts
}

func clamp(v, lo, hi int64) int64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}
