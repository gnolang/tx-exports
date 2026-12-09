// Tests for Tavern Chest v1 (Project Plan, Dec 9 2026): multiple
// competitions, commit-reveal scoring, judge normalisation, recusal,
// weighted rubrics, retention tranches.
//
// Note on test isolation: gno test shares one VM across the test
// functions of a package, so realm state persists between tests — but
// bank balances also persist. Every test starts with resetState() and
// builds its own competition from scratch, and balance assertions are
// relative (before/after) rather than absolute, except where a test
// settles its own competition fully.
//
// Note on time: deadlines are block heights. testing.SkipHeights
// advances the height (5 seconds per height on-chain, so one day is
// about 17,280 heights).
//
// Note on money in tests: gno test does not credit OriginSend coins to
// the realm's bank balance on its own. The create helper therefore does
// both halves of what the chain does on a real call: it sets the send
// envelope (testing.SetOriginSend) and credits the realm address
// (testing.IssueCoins). On-chain, the -send coins land at the realm
// automatically.
package tavernchest

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strings"
	"testing"

	chest "gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	poolGNOT = 30000000 // 30 GNOT in ugnot (the Cup pool)
)

// testAddress derives a deterministic test address from a short name.
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

func organiserAddr() address  { return testAddress("organiser") }
func judgeAddr(n int) address { return testAddress("judge" + string(rune('0'+n))) }
func builderAddr(n int) address {
	return testAddress("builder" + string(rune('0'+n)))
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, denomUGNOT)
}

// asUser switches the calling realm to the given user address.
func asUser(cur realm, addr address) {
	testing.SetRealm(testing.NewUserRealm(addr))
}

// asCrossRealm switches the calling frame to a code realm, so
// cur.Previous().IsUserCall() is false: a call routed through another
// realm, not a direct user call.
func asCrossRealm(cur realm) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/other"))
}

// resetState clears all realm state so each test starts fresh.
func resetState() {
	competitions = avl.Tree{}
	panels = nil
	nextCompID = 0
	totalLocked = 0
	totalPaid = 0
	totalRefunded = 0
}

func cupCriteriaNames() []string {
	return []string{"Clarity", "Setup steps that work", "Explains the Gno design"}
}

func cupCriteriaWeights() []int64 { return []int64{40, 30, 30} }

func cupJudges() []address {
	return []address{judgeAddr(1), judgeAddr(2), judgeAddr(3)}
}

func cupPrizeTable() []int64 { return []int64{15000000, 10000000, 5000000} }

// createCup creates the Tavern Chest Cup: 30 GNOT pool, prizes 15/10/5,
// 3 judges, rubric 40/30/30, submit 100 blocks, commit 100, reveal 100,
// claim 1000. Returns the competition ID and the balance before creation.
func createCup(cur realm, t *testing.T) (string, int64) {
	org := organiserAddr()
	balBefore := Balance()
	asUser(cur, org)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, poolGNOT)))
	testing.IssueCoins(realmAddr(), chain.NewCoins(chain.NewCoin(denomUGNOT, poolGNOT)))
	id := CreateCompetition(cross(cur), "Tavern Chest Cup", cupCriteriaNames(), cupCriteriaWeights(), cupJudges(), cupPrizeTable(), 100, 100, 100, 1000)
	if id != "1" {
		t.Fatalf("expected competition ID 1, got %s", id)
	}
	if Balance() != balBefore+poolGNOT {
		t.Fatalf("expected realm balance %d, got %d", balBefore+poolGNOT, Balance())
	}
	return id, balBefore
}

// submitEntries submits one project per builder, builders 1..n.
func submitEntries(cur realm, t *testing.T, compID string, n int) {
	for i := 1; i <= n; i++ {
		asUser(cur, builderAddr(i))
		Submit(cross(cur), compID, "Project "+string(rune('0'+i)), "https://example.com/p"+string(rune('0'+i)), "")
	}
	if len(GetCompetition(compID).Entries) != n {
		t.Fatalf("expected %d entries, got %d", n, len(GetCompetition(compID).Entries))
	}
}

// advanceSubmissions moves past the submission deadline.
func advanceSubmissions(cur realm) { testing.SkipHeights(101) }

// advanceCommits moves past the commit deadline.
func advanceCommits(cur realm) { testing.SkipHeights(100) }

// advanceReveals moves past the reveal deadline.
func advanceReveals(cur realm) { testing.SkipHeights(100) }

// commitScores commits one judge's scores for one entry.
func commitScores(cur realm, compID, entryID string, judge address, scores []int64, reason, salt string) {
	asUser(cur, judge)
	CommitScores(cross(cur), compID, entryID, chest.CommitHash(entryID, scores, reason, salt))
}

// revealScores reveals one judge's scores for one entry.
func revealScores(cur realm, compID, entryID string, judge address, scores []int64, reason, salt string) {
	asUser(cur, judge)
	RevealScores(cross(cur), compID, entryID, scores, reason, salt)
}

// commitEntry has all 3 judges commit the same scores for one entry.
// Call it for every entry, then advanceCommits, then revealEntry.
func commitEntry(cur realm, compID, entryID string, scores []int64) {
	for j := 1; j <= 3; j++ {
		commitScores(cur, compID, entryID, judgeAddr(j), scores, "judge "+string(rune('0'+j))+" reason", "salt"+string(rune('0'+j)))
	}
}

// revealEntry has all 3 judges reveal the same scores for one entry.
func revealEntry(cur realm, compID, entryID string, scores []int64) {
	for j := 1; j <= 3; j++ {
		revealScores(cur, compID, entryID, judgeAddr(j), scores, "judge "+string(rune('0'+j))+" reason", "salt"+string(rune('0'+j)))
	}
}

// assertAborts fails the test unless fn aborts with exactly msg.
func assertAborts(cur realm, t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort %q, function did not abort", msg)
	}
	got, ok := r.(string)
	if !ok {
		if err, ok := r.(error); ok {
			got = err.Error()
		} else {
			t.Fatalf("expected abort %q, got non-string abort value", msg)
		}
	}
	if got != msg {
		t.Fatalf("expected abort %q, got %q", msg, got)
	}
}

// assertSolvent checks the core invariant: the realm balance covers
// everything all competitions still owe.
func assertSolvent(t *testing.T) {
	if Balance() < totalOwedAll() {
		t.Fatalf("insolvent: balance %d < owed %d", Balance(), totalOwedAll())
	}
}

// --- Full competition: lock to claim to reclaim, balances each step. ---

func TestFullCompetitionLockToClaimToReclaim(cur realm, t *testing.T) {
	resetState()
	compID, balBefore := createCup(cur, t)
	assertSolvent(t)

	submitEntries(cur, t, compID, 3)
	assertSolvent(t)
	advanceSubmissions(cur)

	// Entry 2 wins (raw 100), entry 1 second (80), entry 3 third (50).
	// All judges score identically, so normalisation leaves raws alone.
	commitEntry(cur, compID, "1", []int64{8, 8, 8})
	commitEntry(cur, compID, "2", []int64{10, 10, 10})
	commitEntry(cur, compID, "3", []int64{5, 5, 5})
	advanceCommits(cur)
	revealEntry(cur, compID, "1", []int64{8, 8, 8})
	revealEntry(cur, compID, "2", []int64{10, 10, 10})
	revealEntry(cur, compID, "3", []int64{5, 5, 5})
	assertSolvent(t)
	advanceReveals(cur)

	Finalize(cross(cur), compID)
	board := GetLeaderboard(compID)
	if board[0].ID != "2" || board[1].ID != "1" || board[2].ID != "3" {
		t.Fatalf("wrong ranking: %s, %s, %s", board[0].ID, board[1].ID, board[2].ID)
	}
	if board[0].Prize != 15000000 || board[1].Prize != 10000000 || board[2].Prize != 5000000 {
		t.Fatalf("wrong prizes: %d, %d, %d", board[0].Prize, board[1].Prize, board[2].Prize)
	}
	if board[0].FinalScore100 != 10000 || board[1].FinalScore100 != 8000 || board[2].FinalScore100 != 5000 {
		t.Fatalf("wrong final scores: %d, %d, %d", board[0].FinalScore100, board[1].FinalScore100, board[2].FinalScore100)
	}
	assertSolvent(t)

	// Winner 1 (entry 2, builder 2) claims all three tranches:
	// 25% + 25% + 50% of 15 GNOT = 3.75 + 3.75 + 7.5 GNOT.
	asUser(cur, builderAddr(2))
	Claim(cross(cur), compID)
	if balanceOf(builderAddr(2)) != 3750000 {
		t.Fatalf("expected upfront 3750000, got %d", balanceOf(builderAddr(2)))
	}
	// Tranche 1 needs a majority of judges (2 of 3).
	assertAborts(cur, t, "tranche not approved by a majority of judges", func() {
		asUser(cur, builderAddr(2))
		ClaimTranche(cross(cur), compID, 1)
	})
	asUser(cur, judgeAddr(1))
	ApproveTranche(cross(cur), compID, "2", 1)
	assertAborts(cur, t, "tranche not approved by a majority of judges", func() {
		asUser(cur, builderAddr(2))
		ClaimTranche(cross(cur), compID, 1)
	})
	asUser(cur, judgeAddr(2))
	ApproveTranche(cross(cur), compID, "2", 1)
	asUser(cur, builderAddr(2))
	ClaimTranche(cross(cur), compID, 1)
	if balanceOf(builderAddr(2)) != 7500000 {
		t.Fatalf("expected 7500000 after tranche 1, got %d", balanceOf(builderAddr(2)))
	}
	asUser(cur, judgeAddr(1))
	ApproveTranche(cross(cur), compID, "2", 2)
	asUser(cur, judgeAddr(3))
	ApproveTranche(cross(cur), compID, "2", 2)
	asUser(cur, builderAddr(2))
	ClaimTranche(cross(cur), compID, 2)
	if balanceOf(builderAddr(2)) != 15000000 {
		t.Fatalf("expected full prize 15000000, got %d", balanceOf(builderAddr(2)))
	}
	assertSolvent(t)

	// Winner 2 (entry 1, builder 1) claims only the upfront tranche.
	asUser(cur, builderAddr(1))
	Claim(cross(cur), compID)
	if balanceOf(builderAddr(1)) != 2500000 {
		t.Fatalf("expected upfront 2500000, got %d", balanceOf(builderAddr(1)))
	}

	// Winner 3 (entry 3, builder 3) never claims. Advance past the
	// claim deadline and reclaim: 7.5 GNOT (builder 1's tranches 1+2)
	// + 5 GNOT (builder 3's whole prize) = 12.5 GNOT back.
	testing.SkipHeights(1000)
	asUser(cur, organiserAddr())
	Reclaim(cross(cur), compID)
	if balanceOf(organiserAddr()) != 12500000 {
		t.Fatalf("expected reclaim 12500000, got %d", balanceOf(organiserAddr()))
	}
	if Balance() != balBefore {
		t.Fatalf("expected realm balance back to %d, got %d", balBefore, Balance())
	}
	if totalPaid != 17500000 || totalRefunded != 12500000 {
		t.Fatalf("totals wrong: paid %d refunded %d", totalPaid, totalRefunded)
	}
	assertSolvent(t)
}

// --- Lock rejected when the coins sent are wrong. ---

func TestLockRejectedOnWrongCoins(cur realm, t *testing.T) {
	resetState()
	asUser(cur, organiserAddr())
	// Prize table sums to 30 GNOT but only 29 GNOT sent.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, 29000000)))
	testing.IssueCoins(realmAddr(), chain.NewCoins(chain.NewCoin(denomUGNOT, 29000000)))
	assertAborts(cur, t, "prize table must sum to the locked total", func() {
		CreateCompetition(cross(cur), "Bad lock", cupCriteriaNames(), cupCriteriaWeights(), cupJudges(), cupPrizeTable(), 100, 100, 100, 1000)
	})
	// Zero pool.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, 0)))
	assertAborts(cur, t, "prize table must sum to the locked total", func() {
		CreateCompetition(cross(cur), "Zero pool", cupCriteriaNames(), cupCriteriaWeights(), cupJudges(), cupPrizeTable(), 100, 100, 100, 1000)
	})
	// Rubric weights that do not sum to 100.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, poolGNOT)))
	assertAborts(cur, t, "criterion weights must sum to 100", func() {
		CreateCompetition(cross(cur), "Bad rubric", []string{"A", "B"}, []int64{50, 40}, cupJudges(), cupPrizeTable(), 100, 100, 100, 1000)
	})
	// Duplicate judge.
	assertAborts(cur, t, "duplicate judge", func() {
		CreateCompetition(cross(cur), "Dup judges", cupCriteriaNames(), cupCriteriaWeights(), []address{judgeAddr(1), judgeAddr(1)}, cupPrizeTable(), 100, 100, 100, 1000)
	})
	// Organiser as judge.
	assertAborts(cur, t, "organiser cannot be a judge", func() {
		CreateCompetition(cross(cur), "Org judge", cupCriteriaNames(), cupCriteriaWeights(), []address{organiserAddr(), judgeAddr(1)}, cupPrizeTable(), 100, 100, 100, 1000)
	})
}

// --- A reveal that does not match its commit is rejected. ---

func TestRevealMismatchRejected(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 1)
	advanceSubmissions(cur)

	// Reveal before the commit deadline fails.
	assertAborts(cur, t, "reveal window is not open yet", func() {
		revealScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt1")
	})
	// Reveal without a commit fails.
	advanceCommits(cur)
	assertAborts(cur, t, "judge did not commit for this entry", func() {
		revealScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt1")
	})
	// The commit window is closed in this flow, so use a fresh
	// competition for the mismatch check below.
	resetState()
	compID, _ = createCup(cur, t)
	submitEntries(cur, t, compID, 1)
	advanceSubmissions(cur)
	commitScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt1")
	advanceCommits(cur)
	assertAborts(cur, t, "reveal does not match commit", func() {
		revealScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt2")
	})
	assertAborts(cur, t, "reveal does not match commit", func() {
		revealScores(cur, compID, "1", judgeAddr(1), []int64{9, 8, 8}, "good", "salt1")
	})
	// The correct reveal works.
	revealScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt1")
	// A second reveal for the same entry fails.
	assertAborts(cur, t, "judge already revealed for this entry", func() {
		revealScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt1")
	})
}

// --- A judge who reveals nothing has their scores dropped. ---

func TestJudgeNoRevealDropsScores(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 2)
	advanceSubmissions(cur)
	// Judges 1 and 2 commit and reveal for both entries. Judge 3
	// commits for both but never reveals.
	for j := 1; j <= 2; j++ {
		commitScores(cur, compID, "1", judgeAddr(j), []int64{8, 8, 8}, "good", "salt")
		commitScores(cur, compID, "2", judgeAddr(j), []int64{6, 6, 6}, "ok", "salt")
	}
	commitScores(cur, compID, "1", judgeAddr(3), []int64{10, 10, 10}, "best", "salt")
	commitScores(cur, compID, "2", judgeAddr(3), []int64{10, 10, 10}, "best", "salt")
	advanceCommits(cur)
	for j := 1; j <= 2; j++ {
		revealScores(cur, compID, "1", judgeAddr(j), []int64{8, 8, 8}, "good", "salt")
		revealScores(cur, compID, "2", judgeAddr(j), []int64{6, 6, 6}, "ok", "salt")
	}
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	// Ranking holds on the two revealing judges: entry 1 (80) beats
	// entry 2 (60). Judge 3's 10s never counted.
	board := GetLeaderboard(compID)
	if board[0].ID != "1" || board[1].ID != "2" {
		t.Fatalf("wrong ranking after dropped scores: %s, %s", board[0].ID, board[1].ID)
	}
	if board[0].FinalScore100 != 8000 || board[1].FinalScore100 != 6000 {
		t.Fatalf("wrong scores: %d, %d", board[0].FinalScore100, board[1].FinalScore100)
	}
	// Judge 3's scorecard shows both entries as misses.
	card := GetScorecard(compID, judgeAddr(3))
	if len(card.Scores) != 2 || !card.Scores[0].Missed || !card.Scores[1].Missed {
		t.Fatalf("judge 3 scorecard should show 2 misses: %+v", card.Scores)
	}
	if card.MeanRaw100 != chest.Missing {
		t.Fatalf("judge 3 mean should be missing, got %d", card.MeanRaw100)
	}
}

// --- Recusal leaves an entry with 1 judge: unranked, slot passes on. ---

func TestRecusalLeavesOneJudgeUnranked(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 3)
	advanceSubmissions(cur)
	// Entry 2 is the strongest, but judge 1 recuses from it and judge 2
	// commits but never reveals it: only judge 3 reveals -> unranked.
	asUser(cur, judgeAddr(1))
	DeclareConflict(cross(cur), compID, "2")
	// Judge 1 also recuses from entry 3 (to test recusal blocks commit).
	asUser(cur, judgeAddr(1))
	DeclareConflict(cross(cur), compID, "3")
	assertAborts(cur, t, "judge recused from this entry", func() {
		commitScores(cur, compID, "3", judgeAddr(1), []int64{10, 10, 10}, "mine", "salt")
	})
	// Entries 1 and 3 get full reveals; entry 2 gets judge 3 only.
	// All commits happen before the commit deadline, then all reveals.
	commitEntry(cur, compID, "1", []int64{7, 7, 7})
	commitScores(cur, compID, "2", judgeAddr(2), []int64{10, 10, 10}, "best", "salt")
	commitScores(cur, compID, "2", judgeAddr(3), []int64{10, 10, 10}, "best", "salt")
	commitScores(cur, compID, "3", judgeAddr(2), []int64{6, 6, 6}, "judge 2 reason", "salt2")
	commitScores(cur, compID, "3", judgeAddr(3), []int64{6, 6, 6}, "judge 3 reason", "salt3")
	advanceCommits(cur)
	revealEntry(cur, compID, "1", []int64{7, 7, 7})
	revealScores(cur, compID, "2", judgeAddr(3), []int64{10, 10, 10}, "best", "salt")
	revealScores(cur, compID, "3", judgeAddr(2), []int64{6, 6, 6}, "judge 2 reason", "salt2")
	revealScores(cur, compID, "3", judgeAddr(3), []int64{6, 6, 6}, "judge 3 reason", "salt3")
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	board := GetLeaderboard(compID)
	// Entry 1 ranks first (70), entry 3 second (60); entry 2 unranked
	// even though its one score was 100, and its prize slot (15 GNOT)
	// goes to the next eligible entry.
	if board[0].ID != "1" || board[1].ID != "3" || board[2].ID != "2" {
		t.Fatalf("wrong ranking: %s, %s, %s", board[0].ID, board[1].ID, board[2].ID)
	}
	if board[0].Prize != 15000000 || board[1].Prize != 10000000 {
		t.Fatalf("wrong prizes after recusal: %d, %d", board[0].Prize, board[1].Prize)
	}
	if board[2].FinalScore100 != chest.Missing || board[2].Rank != 0 || board[2].Prize != 0 {
		t.Fatalf("unranked entry should have no score/rank/prize: %+v", board[2])
	}
	// The unused 5 GNOT slot is reclaimable after the claim deadline.
	rep := Solvency(compID)
	if rep.Owed != 25000000 {
		t.Fatalf("expected owed 25000000, got %d", rep.Owed)
	}
}

// --- Tie-breaks: first criterion, then submission order. ---

func TestTieBreaks(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 3)
	advanceSubmissions(cur)
	// Entry 1 [10,5,5] and entry 3 [10,5,5] both raw 70; entry 2 [7,7,7]
	// also raw 70. All judges score identically, so adjusted = raw.
	// Entry 1 wins on first criterion (10) over entry 2 (7); entry 3
	// loses to entry 1 on submission order.
	commitEntry(cur, compID, "1", []int64{10, 5, 5})
	commitEntry(cur, compID, "2", []int64{7, 7, 7})
	commitEntry(cur, compID, "3", []int64{10, 5, 5})
	advanceCommits(cur)
	revealEntry(cur, compID, "1", []int64{10, 5, 5})
	revealEntry(cur, compID, "2", []int64{7, 7, 7})
	revealEntry(cur, compID, "3", []int64{10, 5, 5})
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	board := GetLeaderboard(compID)
	if board[0].ID != "1" || board[1].ID != "3" || board[2].ID != "2" {
		t.Fatalf("wrong tie-break order: %s, %s, %s", board[0].ID, board[1].ID, board[2].ID)
	}
	if board[0].FinalScore100 != 7000 || board[1].FinalScore100 != 7000 || board[2].FinalScore100 != 7000 {
		t.Fatalf("tied scores should all be 7000: %d, %d, %d", board[0].FinalScore100, board[1].FinalScore100, board[2].FinalScore100)
	}
}

// --- Double, early, late and non-winner claims all fail. ---

func TestClaimFailures(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 2)
	advanceSubmissions(cur)
	commitEntry(cur, compID, "1", []int64{9, 9, 9})
	commitEntry(cur, compID, "2", []int64{5, 5, 5})
	advanceCommits(cur)
	revealEntry(cur, compID, "1", []int64{9, 9, 9})
	revealEntry(cur, compID, "2", []int64{5, 5, 5})
	// Early claim, before finalising, fails.
	assertAborts(cur, t, "competition is not finalised yet", func() {
		asUser(cur, builderAddr(1))
		Claim(cross(cur), compID)
	})
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	// Non-winner cannot claim: only 2 entries and 3 prize ranks, but
	// both entries ranked, so use builder 3 (no entry at all).
	assertAborts(cur, t, "caller is not a winner", func() {
		asUser(cur, builderAddr(3))
		Claim(cross(cur), compID)
	})
	// Winner claims once, twice fails.
	asUser(cur, builderAddr(1))
	Claim(cross(cur), compID)
	assertAborts(cur, t, "upfront tranche already claimed", func() {
		asUser(cur, builderAddr(1))
		Claim(cross(cur), compID)
	})
	// Tranche claim without majority approval fails, and a second
	// approval by the same judge fails.
	assertAborts(cur, t, "tranche not approved by a majority of judges", func() {
		asUser(cur, builderAddr(1))
		ClaimTranche(cross(cur), compID, 1)
	})
	asUser(cur, judgeAddr(1))
	ApproveTranche(cross(cur), compID, "1", 1)
	assertAborts(cur, t, "judge already approved this tranche", func() {
		asUser(cur, judgeAddr(1))
		ApproveTranche(cross(cur), compID, "1", 1)
	})
	// Late claim, after the claim deadline, fails.
	testing.SkipHeights(1000)
	assertAborts(cur, t, "claim window is closed", func() {
		asUser(cur, builderAddr(2))
		Claim(cross(cur), compID)
	})
	assertAborts(cur, t, "claim window is closed", func() {
		asUser(cur, builderAddr(1))
		ClaimTranche(cross(cur), compID, 1)
	})
}

// --- A call routed through another realm cannot spend or claim. ---

func TestCrossRealmCannotSpendOrClaim(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 1)
	advanceSubmissions(cur)
	commitEntry(cur, compID, "1", []int64{9, 9, 9})
	advanceCommits(cur)
	revealEntry(cur, compID, "1", []int64{9, 9, 9})
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	// Cross-realm Claim fails on the direct-user-call guard.
	assertAborts(cur, t, "only a direct user call", func() {
		asCrossRealm(cur)
		Claim(cross(cur), compID)
	})
	// Cross-realm CreateCompetition fails the same way.
	asCrossRealm(cur)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, poolGNOT)))
	assertAborts(cur, t, "only a direct user call", func() {
		CreateCompetition(cross(cur), "Attack", cupCriteriaNames(), cupCriteriaWeights(), cupJudges(), cupPrizeTable(), 100, 100, 100, 1000)
	})
	// Cross-realm Submit fails the same way.
	assertAborts(cur, t, "only a direct user call", func() {
		Submit(cross(cur), compID, "Attack", "https://example.com/attack", "")
	})
	// And a direct user claim still works afterwards.
	asUser(cur, builderAddr(1))
	Claim(cross(cur), compID)
	if balanceOf(builderAddr(1)) != 3750000 {
		t.Fatalf("expected upfront 3750000 after cross-realm attempts, got %d", balanceOf(builderAddr(1)))
	}
}

// --- Judges cannot submit; non-judges cannot commit or reveal. ---

func TestJudgeAndNonJudgeGuards(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	assertAborts(cur, t, "judges cannot submit entries", func() {
		asUser(cur, judgeAddr(1))
		Submit(cross(cur), compID, "Judge entry", "https://example.com/j", "")
	})
	submitEntries(cur, t, compID, 1)
	advanceSubmissions(cur)
	assertAborts(cur, t, "caller is not a judge", func() {
		asUser(cur, builderAddr(1))
		CommitScores(cross(cur), compID, "1", chest.CommitHash("1", []int64{8, 8, 8}, "x", "s"))
	})
	commitScores(cur, compID, "1", judgeAddr(1), []int64{8, 8, 8}, "good", "salt")
	advanceCommits(cur)
	assertAborts(cur, t, "caller is not a judge", func() {
		asUser(cur, builderAddr(1))
		RevealScores(cross(cur), compID, "1", []int64{8, 8, 8}, "good", "salt")
	})
	// Commit after the commit deadline fails.
	assertAborts(cur, t, "commit window is closed", func() {
		commitScores(cur, compID, "1", judgeAddr(2), []int64{8, 8, 8}, "good", "salt")
	})
	// DeclareConflict after the commit deadline fails.
	assertAborts(cur, t, "conflicts must be declared before the commit deadline", func() {
		asUser(cur, judgeAddr(2))
		DeclareConflict(cross(cur), compID, "1")
	})
}

// --- Terms are frozen from the first submission. ---

func TestTermsFrozen(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	original := GetCompetition(compID)
	submitEntries(cur, t, compID, 1)
	after := GetCompetition(compID)
	if original.Title != after.Title || len(original.Judges) != len(after.Judges) ||
		len(original.PrizeTable) != len(after.PrizeTable) ||
		original.SubmitEnd != after.SubmitEnd || original.CommitEnd != after.CommitEnd ||
		original.RevealEnd != after.RevealEnd || original.ClaimEnd != after.ClaimEnd ||
		original.Locked != after.Locked {
		t.Fatalf("competition terms changed after Submit")
	}
	for i := range original.Judges {
		if original.Judges[i] != after.Judges[i] {
			t.Fatalf("judges changed after Submit")
		}
	}
	for i := range original.PrizeTable {
		if original.PrizeTable[i] != after.PrizeTable[i] {
			t.Fatalf("prize table changed after Submit")
		}
	}
	for i := range original.Rubric.Criteria {
		if original.Rubric.Criteria[i] != after.Rubric.Criteria[i] {
			t.Fatalf("rubric changed after Submit")
		}
	}
	// There is no function that changes judges, rubric, prize table or
	// deadlines: the only state transitions are Submit / DeclareConflict /
	// CommitScores / RevealScores / Finalize / Claim / Reclaim, and none
	// of them touch the terms above.
}

// --- Solvency, scorecards, leaderboard and Render routes. ---

func TestSolvencyScorecardAndRender(cur realm, t *testing.T) {
	resetState()
	compID, _ := createCup(cur, t)
	submitEntries(cur, t, compID, 2)
	advanceSubmissions(cur)
	// Judge 1 is harsh (scores 50), judge 2 lenient (90), judge 3 middle
	// (70) — normalisation should pull them together.
	commitScores(cur, compID, "1", judgeAddr(1), []int64{5, 5, 5}, "harsh", "s1")
	commitScores(cur, compID, "1", judgeAddr(2), []int64{9, 9, 9}, "lenient", "s2")
	commitScores(cur, compID, "1", judgeAddr(3), []int64{7, 7, 7}, "middle", "s3")
	commitScores(cur, compID, "2", judgeAddr(1), []int64{5, 5, 5}, "harsh", "s1")
	commitScores(cur, compID, "2", judgeAddr(2), []int64{9, 9, 9}, "lenient", "s2")
	commitScores(cur, compID, "2", judgeAddr(3), []int64{7, 7, 7}, "middle", "s3")
	advanceCommits(cur)
	for j := 1; j <= 3; j++ {
		scores := []int64{5, 5, 5}
		reason := "harsh"
		if j == 2 {
			scores = []int64{9, 9, 9}
			reason = "lenient"
		}
		if j == 3 {
			scores = []int64{7, 7, 7}
			reason = "middle"
		}
		revealScores(cur, compID, "1", judgeAddr(j), scores, reason, "s"+string(rune('0'+j)))
		revealScores(cur, compID, "2", judgeAddr(j), scores, reason, "s"+string(rune('0'+j)))
	}
	advanceReveals(cur)
	Finalize(cross(cur), compID)
	// All judges scored both entries identically, so every entry's
	// adjusted score is the global mean 70.00 for every judge.
	board := GetLeaderboard(compID)
	if board[0].FinalScore100 != 7000 || board[1].FinalScore100 != 7000 {
		t.Fatalf("normalised scores should both be 7000: %d, %d", board[0].FinalScore100, board[1].FinalScore100)
	}
	// Judge 1 (harsh, mean 50) gets a +20.00 offset; judge 2 (lenient,
	// mean 90) gets -20.00.
	card1 := GetScorecard(compID, judgeAddr(1))
	if card1.Offset100 != 2000 {
		t.Fatalf("judge 1 offset should be 2000, got %d", card1.Offset100)
	}
	card2 := GetScorecard(compID, judgeAddr(2))
	if card2.Offset100 != -2000 {
		t.Fatalf("judge 2 offset should be -2000, got %d", card2.Offset100)
	}
	// Solvency: 30 GNOT locked, 0 paid, 25 GNOT owed (15+10), 5 GNOT
	// reclaimable (the unused 3rd slot).
	rep := Solvency(compID)
	if rep.Locked != poolGNOT || rep.Paid != 0 || rep.Owed != 25000000 || rep.Reclaimable != 5000000 {
		t.Fatalf("wrong solvency: %+v", rep)
	}
	if !rep.Solvent {
		t.Fatalf("realm should be solvent")
	}
	// Render routes.
	out := Render("")
	if !strings.Contains(out, "Tavern Chest") || !strings.Contains(out, "30 GNOT") {
		t.Fatalf("index render missing title/pool:\n%s", out)
	}
	out = Render("/c/1")
	if !strings.Contains(out, "Tavern Chest Cup") || !strings.Contains(out, "Leaderboard") {
		t.Fatalf("competition render missing title/leaderboard:\n%s", out)
	}
	out = Render("/c/1/e/1")
	if !strings.Contains(out, "Project 1") || !strings.Contains(out, "harsh") {
		t.Fatalf("entry render missing title/reason:\n%s", out)
	}
	out = Render("/c/1/j/" + string(judgeAddr(1)))
	if !strings.Contains(out, "scorecard") || !strings.Contains(out, "+20.00") {
		t.Fatalf("judge render missing scorecard/offset:\n%s", out)
	}
	out = Render("/c/1/audit")
	if !strings.Contains(out, "Pool audit") || !strings.Contains(out, "Solvent: yes") {
		t.Fatalf("audit render missing audit/solvency:\n%s", out)
	}
	out = Render("/guide")
	if !strings.Contains(out, "How Tavern Chest works") || !strings.Contains(out, "gnokey") {
		t.Fatalf("guide render missing content:\n%s", out)
	}
	// The ":c" notation from the plan also routes.
	out = Render("/:c/1")
	if !strings.Contains(out, "Tavern Chest Cup") {
		t.Fatalf("':c' route did not render the competition:\n%s", out)
	}
}

// --- A second competition in the same realm is independent. ---

func TestSecondCompetitionIndependent(cur realm, t *testing.T) {
	resetState()
	compID1, _ := createCup(cur, t)
	// A second competition: different organiser, 10 GNOT, 1 judge, 1 rank.
	asUser(cur, testAddress("organiser2"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(denomUGNOT, 10000000)))
	testing.IssueCoins(realmAddr(), chain.NewCoins(chain.NewCoin(denomUGNOT, 10000000)))
	id2 := CreateCompetition(cross(cur), "Second Cup", cupCriteriaNames(), cupCriteriaWeights(), []address{judgeAddr(1)}, []int64{10000000}, 100, 100, 100, 1000)
	if id2 != "2" {
		t.Fatalf("expected competition ID 2, got %s", id2)
	}
	comps := ListCompetitions()
	if len(comps) != 2 {
		t.Fatalf("expected 2 competitions, got %d", len(comps))
	}
	if comps[0].ID != "1" || comps[1].ID != "2" {
		t.Fatalf("wrong competition order: %s, %s", comps[0].ID, comps[1].ID)
	}
	// Reclaiming the second competition does not touch the first.
	testing.SkipHeights(1400)
	asUser(cur, testAddress("organiser2"))
	Reclaim(cross(cur), "2")
	if GetCompetition(compID1).Locked != poolGNOT {
		t.Fatalf("first competition changed after second reclaim")
	}
	if GetCompetition("2").Reclaimed != true {
		t.Fatalf("second competition should be reclaimed")
	}
}
