// Tests for the pure scoring package. The normalisation test uses a
// hand-worked example, computed by hand before coding:
//
//	Judge A raws: [80, 60, 40] -> m_A = 60
//	Judge B raws: [90, 70, 80] -> m_B = 80
//	M = (80+60+40+90+70+80)/6 = 70
//	Adjusted (x100): A: e1 8000-6000+7000=9000, e2 7000, e3 5000
//	                 B: e1 9000-8000+7000=8000, e2 6000, e3 7000
//	Entry scores: e1 (9000+8000)/2 = 8500, e2 6500, e3 6000.
package chest

import "testing"

func cupRubric() Rubric {
	return Rubric{Criteria: []Criterion{
		{Name: "Clarity", Weight: 40},
		{Name: "Setup steps that work", Weight: 30},
		{Name: "Explains the Gno design", Weight: 30},
	}}
}

func TestValidateRubric(t *testing.T) {
	if err := ValidateRubric(cupRubric()); err != nil {
		t.Fatalf("valid rubric rejected: %v", err)
	}
	if err := ValidateRubric(Rubric{Criteria: []Criterion{{Name: "A", Weight: 50}, {Name: "B", Weight: 40}}}); err == nil {
		t.Fatalf("weights summing to 90 accepted")
	}
	if err := ValidateRubric(Rubric{Criteria: []Criterion{{Name: "A", Weight: 100}, {Name: "B", Weight: 0}}}); err == nil {
		t.Fatalf("zero weight accepted")
	}
	if err := ValidateRubric(Rubric{Criteria: []Criterion{{Name: "", Weight: 100}}}); err == nil {
		t.Fatalf("empty criterion name accepted")
	}
	if err := ValidateRubric(Rubric{}); err == nil {
		t.Fatalf("empty rubric accepted")
	}
	if err := ValidateRubric(Rubric{Criteria: []Criterion{
		{Name: "A", Weight: 20}, {Name: "B", Weight: 20}, {Name: "C", Weight: 20},
		{Name: "D", Weight: 20}, {Name: "E", Weight: 20}, {Name: "F", Weight: 0},
	}}); err == nil {
		t.Fatalf("6 criteria accepted")
	}
}

func TestWeightedTotal(t *testing.T) {
	// [10, 5, 0] -> (10*40 + 5*30 + 0*30)/10 = 550/10 = 55.
	got, err := WeightedTotal([]int64{10, 5, 0}, cupRubric())
	if err != nil {
		t.Fatalf("WeightedTotal error: %v", err)
	}
	if got != 55 {
		t.Fatalf("expected 55, got %d", got)
	}
	got, err = WeightedTotal([]int64{10, 10, 10}, cupRubric())
	if err != nil || got != 100 {
		t.Fatalf("perfect scores: got %d, err %v", got, err)
	}
	got, err = WeightedTotal([]int64{0, 0, 0}, cupRubric())
	if err != nil || got != 0 {
		t.Fatalf("zero scores: got %d, err %v", got, err)
	}
	if _, err := WeightedTotal([]int64{11, 5, 0}, cupRubric()); err == nil {
		t.Fatalf("score 11 accepted")
	}
	if _, err := WeightedTotal([]int64{10, 5}, cupRubric()); err == nil {
		t.Fatalf("wrong number of scores accepted")
	}
}

func TestCommitHash(t *testing.T) {
	h1 := CommitHash("1", []int64{8, 9, 7}, "good work", "salt1")
	h2 := CommitHash("1", []int64{8, 9, 7}, "good work", "salt1")
	if h1 != h2 {
		t.Fatalf("commit hash not deterministic")
	}
	if len(h1) != 64 {
		t.Fatalf("commit hash should be 64 hex chars, got %d: %s", len(h1), h1)
	}
	if CommitHash("1", []int64{8, 9, 7}, "good work", "salt2") == h1 {
		t.Fatalf("commit hash ignores salt")
	}
	if CommitHash("1", []int64{8, 9, 8}, "good work", "salt1") == h1 {
		t.Fatalf("commit hash ignores scores")
	}
	if CommitHash("1", []int64{8, 9, 7}, "other reason", "salt1") == h1 {
		t.Fatalf("commit hash ignores reason")
	}
	if CommitHash("2", []int64{8, 9, 7}, "good work", "salt1") == h1 {
		t.Fatalf("commit hash ignores entry ID")
	}
}

func TestNormaliseHandWorked(t *testing.T) {
	raws := [][]int64{
		{80, 60, 40}, // judge A, m_A = 60
		{90, 70, 80}, // judge B, m_B = 80
	}
	adj := Normalise(raws)
	want := [][]int64{
		{9000, 7000, 5000},
		{8000, 6000, 7000},
	}
	for j := range want {
		for e := range want[j] {
			if adj[j][e] != want[j][e] {
				t.Fatalf("adjusted[%d][%d] = %d, want %d", j, e, adj[j][e], want[j][e])
			}
		}
	}
	// Entry scores from the adjusted matrix, column by column.
	for e, wantScore := range []int64{8500, 6500, 6000} {
		col := []int64{adj[0][e], adj[1][e]}
		score, count := EntryScore(col)
		if count != 2 || score != wantScore {
			t.Fatalf("entry %d: score %d (count %d), want %d (count 2)", e, score, count, wantScore)
		}
	}
}

func TestNormaliseMissingAndClamp(t *testing.T) {
	// Judge B never revealed for entry 2 (Missing); judge A is harsh.
	raws := [][]int64{
		{50, 50, 50},        // judge A, m_A = 50
		{100, 100, Missing}, // judge B, m_B = 100
	}
	adj := Normalise(raws)
	// M = (50+50+50+100+100)/5 = 70.
	// A: 5000-5000+7000 = 7000 for all three.
	// B: 10000-10000+7000 = 7000 for entries 0,1; Missing for entry 2.
	if adj[0][0] != 7000 || adj[1][0] != 7000 {
		t.Fatalf("unexpected adjusted: %v", adj)
	}
	if adj[1][2] != Missing {
		t.Fatalf("missing not preserved: %v", adj)
	}
	score, count := EntryScore([]int64{adj[0][2], adj[1][2]})
	if count != 1 || score != 7000 {
		t.Fatalf("single-judge entry: score %d count %d", score, count)
	}
	// Clamp: a judge 100 points below the mean cannot push an entry below 0.
	raws2 := [][]int64{{0, 0}, {100, 100}}
	adj2 := Normalise(raws2)
	// m_A = 0, m_B = 100, M = 50. A e0: 0-0+5000 = 5000; B e0: 10000-10000+5000 = 5000.
	if adj2[0][0] != 5000 || adj2[1][0] != 5000 {
		t.Fatalf("clamp case wrong: %v", adj2)
	}
}

func TestEntryScoreEmpty(t *testing.T) {
	score, count := EntryScore([]int64{Missing, Missing})
	if score != Missing || count != 0 {
		t.Fatalf("empty entry: score %d count %d", score, count)
	}
}

func TestRankEntries(t *testing.T) {
	entries := []RankedEntry{
		{EntryID: "2", Score100: 8500, FirstCrit100: 9000, SubmittedAt: 20},
		{EntryID: "1", Score100: 8500, FirstCrit100: 8000, SubmittedAt: 10},
		{EntryID: "3", Score100: Missing, FirstCrit100: Missing, SubmittedAt: 30},
		{EntryID: "4", Score100: 9000, FirstCrit100: 5000, SubmittedAt: 40},
	}
	ranked := RankEntries(entries)
	// 4 first (90.00), then 2 (tie 85.00, better first criterion than 1),
	// then 1, then unranked 3 last.
	want := []string{"4", "2", "1", "3"}
	for i, id := range want {
		if ranked[i].EntryID != id {
			t.Fatalf("rank %d = %s, want %s (full order %v)", i, ranked[i].EntryID, id, ranked)
		}
	}
	// Tie on score and first criterion: earlier submission wins.
	tied := []RankedEntry{
		{EntryID: "b", Score100: 7000, FirstCrit100: 7000, SubmittedAt: 20},
		{EntryID: "a", Score100: 7000, FirstCrit100: 7000, SubmittedAt: 10},
	}
	ranked = RankEntries(tied)
	if ranked[0].EntryID != "a" || ranked[1].EntryID != "b" {
		t.Fatalf("submission-order tie-break wrong: %v", ranked)
	}
	// Input slice is not modified.
	if entries[0].EntryID != "2" {
		t.Fatalf("RankEntries modified its input")
	}
}

func TestValidatePrizeTable(t *testing.T) {
	if err := ValidatePrizeTable([]int64{15000000, 10000000, 5000000}, 30000000); err != nil {
		t.Fatalf("valid prize table rejected: %v", err)
	}
	if err := ValidatePrizeTable([]int64{15000000, 10000000}, 30000000); err == nil {
		t.Fatalf("prize table not summing to total accepted")
	}
	if err := ValidatePrizeTable([]int64{15000000, 0, 5000000}, 20000000); err == nil {
		t.Fatalf("zero prize amount accepted")
	}
	if err := ValidatePrizeTable([]int64{}, 30000000); err == nil {
		t.Fatalf("empty prize table accepted")
	}
}

func TestTrancheAmounts(t *testing.T) {
	// Cup pool: 30 GNOT = 30,000,000 ugnot; prizes 15/10/5 GNOT.
	got := TrancheAmounts(15000000)
	if got != [3]int64{3750000, 3750000, 7500000} {
		t.Fatalf("15 GNOT tranches = %v", got)
	}
	got = TrancheAmounts(100)
	if got != [3]int64{25, 25, 50} {
		t.Fatalf("100 ugnot tranches = %v", got)
	}
	// Rounding remainder goes to the last tranche: 101 -> 25/25/51.
	got = TrancheAmounts(101)
	if got != [3]int64{25, 25, 51} {
		t.Fatalf("101 ugnot tranches = %v", got)
	}
	if got[0]+got[1]+got[2] != 101 {
		t.Fatalf("tranches do not sum to prize")
	}
}
