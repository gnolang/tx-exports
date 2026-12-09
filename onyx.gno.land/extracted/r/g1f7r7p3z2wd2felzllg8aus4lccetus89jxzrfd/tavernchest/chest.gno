// Package tavernchest is Tavern Chest: judged prize competitions run
// entirely in a Gno realm, on Gno.land.
//
// An organiser locks the full prize pool on day one, in public. Builders
// submit entries. A named judge panel scores each entry on a weighted
// rubric, with hidden scores (commit-reveal), public reasons, conflict
// recusal, and judge normalisation. The realm ranks the entries and pays
// a fixed prize table to winners who claim. No one can move the money
// after the lock. Unclaimed prizes return to the organiser after the
// claim deadline.
//
// This is the v1 build for the Tavern Chest Project Plan (Dec 9 2026,
// Joel Adeleye). It supersedes the Dec 7 single-chest build: multiple
// competitions per realm, commit-reveal scoring, normalisation, recusal,
// weighted rubrics, and retention tranches.
//
// Money rules:
//   - The pool for a competition is the ugnot sent with
//     CreateCompetition, and it must equal the prize table exactly.
//   - A prize is split into tranches, default 25% upfront, 25% at
//     checkpoint 1, 50% at checkpoint 2 (see chest.TrancheAmounts).
//     Claim pays the upfront tranche; ClaimTranche pays a later tranche
//     once a majority of judges approved it.
//   - At every height, the realm balance is at least what it still owes:
//     Solvency() lets anyone check that.
//   - After the lock, no function moves money except Claim, ClaimTranche
//     and Reclaim. There is no admin, no pause, no withdrawal.
//   - Every payout records its state change before sending coins.
//   - One claim per winner per tranche; a second attempt fails.
//
// Scoring rules (math lives in gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0):
//   - Deadlines are block heights, set at creation from durations in
//     blocks (about 5 seconds per block on Onyx: 1 day is ~17,280 heights).
//   - Commit before the commit deadline, reveal after it and before the
//     reveal deadline. A reveal must match its commit hash exactly.
//   - A judge who commits but never reveals has those scores dropped;
//     the miss shows on their scorecard.
//   - An entry with fewer than 2 revealing, non-recused judges is
//     unranked, and its prize slot goes to the next eligible entry.
//   - Ties go to the higher score on the first criterion, then to the
//     earlier submission.
//   - Judges, rubric, prize table and deadlines are frozen from the
//     first submission. There is no function that changes them, and no
//     judge registration after creation.
//
// Gno v1.8 APIs, verified against the v1.8.0 source (see the Dec 10
// spike in /tmp/spike, TestSpikeLockAndClaim): block height is
// chain/runtime.ChainHeight(); competitions live in an
// gno.land/p/nt/avl/v0 Tree; judge membership is
// gno.land/p/moul/authz/v0 MemberAuthority.Has; the pool is read with
// unsafe.OriginSend() behind an IsUserCall guard; payouts use
// banker.NewBanker(banker.BankerTypeRealmSend, cur); the commit hash is
// sha256.Sum256 (Gno exposes no streaming hash) + hex.EncodeToString.
package tavernchest

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v0"
	"gno.land/p/moul/authz/v0"
	"gno.land/p/nt/avl/v0"
)

const (
	// pkgPath is the realm's own path. Change this to the deployer's
	// address before deploying to testnet, e.g.
	// gno.land/r/<your-address>/tavernchest, and update gnomod.toml
	// to match. The pure scoring package path in the import above
	// changes the same way: gno.land/p/<your-address>/chest/v0.
	pkgPath    = "gno.land/r/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/tavernchest"
	denomUGNOT = "ugnot"

	maxJudges    = 10
	maxEntries   = 50
	maxReasonLen = 200
)

// Phase is where a competition is in its lifecycle.
type Phase string

const (
	PhaseSubmissions Phase = "submissions" // accepting entries
	PhaseCommit      Phase = "commit"      // submissions closed, judges committing
	PhaseReveal      Phase = "reveal"      // commits closed, judges revealing
	PhaseFinalised   Phase = "finalised"   // ranked, winners can claim
	PhaseReclaimed   Phase = "reclaimed"   // settled, remainder returned
)

// RevealedScore is one judge's revealed scores for one entry.
type RevealedScore struct {
	Judge  address
	Scores []int64 // per criterion, 0-10
	Reason string
	Raw    int64 // weighted total, 0-100
	At     int64 // block height of the reveal
}

// Entry is one builder's submission to a competition.
type Entry struct {
	ID          string
	Builder     address
	Title       string
	Link        string
	RealmPath   string // optional realm path of the project
	SubmittedAt int64  // block height
	// Finalised scoring. FinalScore100 is chest.Missing (-1) when the
	// entry is unranked or the competition is not finalised yet.
	FinalScore100 int64
	FirstCrit100  int64
	Rank          int   // 1-based among ranked entries, 0 = unranked
	Prize         int64 // total ugnot for this rank, 0 if unranked
	Claimed       [3]bool
}

// Competition is one judged prize competition.
type Competition struct {
	ID          string
	Organiser   address
	Title       string
	Rubric      chest.Rubric
	Judges      []address
	PrizeTable  []int64 // ugnot per rank; sums to Locked
	Locked      int64   // ugnot locked at creation
	SubmitEnd   int64   // block height: submissions close
	CommitEnd   int64   // block height: commits close, reveals open
	RevealEnd   int64   // block height: reveals close, anyone may finalise
	ClaimEnd    int64   // block height: claims close, organiser may reclaim
	CreatedAt   int64   // block height
	Entries     []Entry
	Commits     map[string]map[address]string // entryID -> judge -> commit hash
	Revealed    map[string]map[address]RevealedScore
	Recused     map[string]map[address]bool           // entryID -> judge -> recused
	Approvals   map[string]map[int64]map[address]bool // entryID -> tranche -> judge -> approved
	Finalised   bool
	FinalisedAt int64
	Reclaimed   bool
	PaidOut     int64 // ugnot paid out of this competition so far
}

// JudgeScore is one judge's record for one entry, on a scorecard.
type JudgeScore struct {
	EntryID     string
	Raw         int64 // -1 = no reveal
	Adjusted100 int64 // -1 = not finalised / no reveal
	Committed   bool
	Revealed    bool
	Recused     bool
	Missed      bool // committed but never revealed
}

// Scorecard is one judge's full record for a competition.
type Scorecard struct {
	Judge      address
	MeanRaw100 int64 // judge's mean raw, x100; -1 if no reveals
	Offset100  int64 // global mean minus judge mean, x100; -1 if not finalised
	Scores     []JudgeScore
}

// SolvencyReport is the public pool audit for one competition.
type SolvencyReport struct {
	CompID       string
	Locked       int64
	Paid         int64
	Owed         int64 // unpaid prizes for ranked entries (all tranches)
	Reclaimable  int64 // Locked - Paid - Owed (or Locked - Paid after ClaimEnd)
	RealmBalance int64
	Solvent      bool // realm balance covers what all competitions still owe
}

// Realm state.
var competitions avl.Tree                    // competition ID string -> *Competition
var panels map[string]*authz.MemberAuthority // competition ID -> judge panel
var nextCompID int64
var totalLocked int64
var totalPaid int64
var totalRefunded int64

// height returns the current block height.
func height() int64 { return runtime.ChainHeight() }

// caller returns the address that called this realm.
func caller(cur realm) address { return cur.Previous().Address() }

// realmAddr returns this realm's own address (the pool holder).
func realmAddr() address { return chain.PackageAddress(pkgPath) }

// Balance returns the ugnot currently held by the realm.
func Balance() int64 {
	return banker.NewReadonlyBanker().GetCoin(realmAddr(), denomUGNOT)
}

// send moves ugnot from this realm to dest. The whole transaction aborts
// if the realm does not hold enough.
func send(cur realm, dest address, amount int64) {
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bnk.SendCoins(cur.Address(), dest, chain.NewCoins(chain.NewCoin(denomUGNOT, amount)))
}

// getComp returns the competition with the given ID, or panics.
func getComp(compID string) *Competition {
	v := competitions.Get(compID)
	if v == nil {
		panic("unknown competition")
	}
	comp, ok := v.(*Competition)
	if !ok || comp == nil {
		panic("unknown competition")
	}
	return comp
}

// phaseOf returns the competition's current phase from the block height.
func phaseOf(comp *Competition) Phase {
	if comp.Reclaimed {
		return PhaseReclaimed
	}
	h := height()
	if h < comp.SubmitEnd {
		return PhaseSubmissions
	}
	if h < comp.CommitEnd {
		return PhaseCommit
	}
	if h < comp.RevealEnd {
		return PhaseReveal
	}
	return PhaseFinalised
}

// isJudge reports whether addr is on the competition's judge panel.
// Membership is checked through the authz MemberAuthority, not a
// hand-rolled list scan: the panel is the authority for this panel.
func isJudge(compID string, addr address) bool {
	panel := panels[compID]
	if panel == nil {
		return false
	}
	return panel.Has(addr)
}

// findEntry returns the index of the entry with the given ID.
func findEntry(comp *Competition, entryID string) (int, bool) {
	for i, e := range comp.Entries {
		if e.ID == entryID {
			return i, true
		}
	}
	return -1, false
}

// trancheAmounts returns the three tranche amounts for a prize.
func trancheAmounts(prize int64) [3]int64 {
	return chest.TrancheAmounts(prize)
}

// unpaidFor returns the ugnot still owed to one ranked entry: the
// tranches it has not claimed yet.
func unpaidFor(e *Entry) int64 {
	if e.Rank == 0 || e.Prize <= 0 {
		return 0
	}
	amounts := trancheAmounts(e.Prize)
	var owed int64
	for t := 0; t < 3; t++ {
		if !e.Claimed[t] {
			owed += amounts[t]
		}
	}
	return owed
}

// owedTotal returns the ugnot the competition still owes across all
// ranked entries (all unclaimed tranches).
func owedTotal(comp *Competition) int64 {
	// After a reclaim, unclaimed prizes are forfeit: nothing is owed.
	if comp.Reclaimed {
		return 0
	}
	var owed int64
	for i := range comp.Entries {
		owed += unpaidFor(&comp.Entries[i])
	}
	return owed
}

// totalOwedAll returns what every competition in this realm still owes.
func totalOwedAll() int64 {
	var owed int64
	competitions.Iterate("", "", func(key string, value any) bool {
		if comp, ok := value.(*Competition); ok && comp != nil {
			owed += owedTotal(comp)
		}
		return false
	})
	return owed
}

// CreateCompetition creates a competition and locks its prize pool.
//
// The caller sends the pool as ugnot with the call; it must equal the
// prize table total exactly. The caller becomes the organiser. Deadlines
// are durations in blocks from now (about 5 seconds per block on Onyx).
func CreateCompetition(cur realm, title string, criteriaNames []string, criteriaWeights []int64, judges []address, prizeTable []int64, submitBlocks int64, commitBlocks int64, revealBlocks int64, claimBlocks int64) string {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	if title == "" {
		panic("title must not be empty")
	}
	if len(criteriaNames) != len(criteriaWeights) {
		panic("criteria names and weights must match")
	}
	rubric := chest.Rubric{}
	for i, name := range criteriaNames {
		rubric.Criteria = append(rubric.Criteria, chest.Criterion{Name: name, Weight: criteriaWeights[i]})
	}
	if err := chest.ValidateRubric(rubric); err != nil {
		panic(err.Error())
	}
	if len(judges) < 1 || len(judges) > maxJudges {
		panic("need 1-10 judges")
	}
	organiser := caller(cur)
	for i, j := range judges {
		if j == organiser {
			panic("organiser cannot be a judge")
		}
		for k := 0; k < i; k++ {
			if judges[k] == j {
				panic("duplicate judge")
			}
		}
	}
	if submitBlocks < 1 || commitBlocks < 1 || revealBlocks < 1 || claimBlocks < 1 {
		panic("all phase durations must be at least 1 block")
	}
	// The pool is the ugnot sent with this call. Paired with the
	// IsUserCall check above, this amount has landed at the realm.
	pool := unsafe.OriginSend().AmountOf(denomUGNOT)
	if err := chest.ValidatePrizeTable(prizeTable, pool); err != nil {
		panic(err.Error())
	}

	now := height()
	nextCompID++
	id := strconv.FormatInt(nextCompID, 10)
	comp := &Competition{
		ID:         id,
		Organiser:  organiser,
		Title:      title,
		Rubric:     rubric,
		Judges:     append([]address(nil), judges...),
		PrizeTable: append([]int64(nil), prizeTable...),
		Locked:     pool,
		SubmitEnd:  now + submitBlocks,
		CommitEnd:  now + submitBlocks + commitBlocks,
		RevealEnd:  now + submitBlocks + commitBlocks + revealBlocks,
		ClaimEnd:   now + submitBlocks + commitBlocks + revealBlocks + claimBlocks,
		CreatedAt:  now,
		Commits:    make(map[string]map[address]string),
		Revealed:   make(map[string]map[address]RevealedScore),
		Recused:    make(map[string]map[address]bool),
		Approvals:  make(map[string]map[int64]map[address]bool),
	}
	competitions.Set(id, comp)
	if panels == nil {
		panels = make(map[string]*authz.MemberAuthority)
	}
	panels[id] = authz.NewMemberAuthority(judges...)
	totalLocked += pool
	return id
}

// Submit adds one entry to a competition. Anyone except a judge may
// submit, before the submission deadline. One submission per builder.
func Submit(cur realm, compID string, title string, link string, realmPath string) string {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	if phaseOf(comp) != PhaseSubmissions {
		panic("submissions are closed")
	}
	if title == "" || link == "" {
		panic("title and link must not be empty")
	}
	builder := caller(cur)
	if isJudge(compID, builder) {
		panic("judges cannot submit entries")
	}
	if len(comp.Entries) >= maxEntries {
		panic("competition is full")
	}
	for _, e := range comp.Entries {
		if e.Builder == builder {
			panic("one submission per builder")
		}
	}
	id := strconv.Itoa(len(comp.Entries) + 1)
	comp.Entries = append(comp.Entries, Entry{
		ID:            id,
		Builder:       builder,
		Title:         title,
		Link:          link,
		RealmPath:     realmPath,
		SubmittedAt:   height(),
		FinalScore100: chest.Missing,
		FirstCrit100:  chest.Missing,
	})
	return id
}

// DeclareConflict recuses a judge from one entry. It must happen before
// the commit deadline, and before that judge commits for the entry.
// A recused judge cannot commit or reveal for that entry, and their
// scores do not count towards it.
func DeclareConflict(cur realm, compID string, entryID string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	judge := caller(cur)
	if !isJudge(compID, judge) {
		panic("caller is not a judge")
	}
	if height() >= comp.CommitEnd {
		panic("conflicts must be declared before the commit deadline")
	}
	if _, ok := findEntry(comp, entryID); !ok {
		panic("unknown entry")
	}
	if comp.Commits[entryID] != nil && comp.Commits[entryID][judge] != "" {
		panic("judge already committed for this entry")
	}
	if comp.Recused[entryID] == nil {
		comp.Recused[entryID] = make(map[address]bool)
	}
	comp.Recused[entryID][judge] = true
}

// CommitScores stores a judge's commit hash for one entry, before the
// commit deadline. The hash is sha256 of entry ID, scores, reason and
// salt; the scores themselves stay hidden until the reveal.
func CommitScores(cur realm, compID string, entryID string, commitHash string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	judge := caller(cur)
	if !isJudge(compID, judge) {
		panic("caller is not a judge")
	}
	if height() >= comp.CommitEnd {
		panic("commit window is closed")
	}
	if height() < comp.SubmitEnd {
		panic("submissions are still open")
	}
	if _, ok := findEntry(comp, entryID); !ok {
		panic("unknown entry")
	}
	if comp.Recused[entryID] != nil && comp.Recused[entryID][judge] {
		panic("judge recused from this entry")
	}
	if len(commitHash) != 64 {
		panic("commit hash must be 64 hex characters")
	}
	if comp.Commits[entryID] == nil {
		comp.Commits[entryID] = make(map[address]string)
	}
	if comp.Commits[entryID][judge] != "" {
		panic("judge already committed for this entry")
	}
	comp.Commits[entryID][judge] = commitHash
}

// RevealScores reveals a judge's scores for one entry, after the commit
// deadline and before the reveal deadline. The reveal must match the
// stored commit hash exactly, or it is rejected.
func RevealScores(cur realm, compID string, entryID string, scores []int64, reason string, salt string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	judge := caller(cur)
	if !isJudge(compID, judge) {
		panic("caller is not a judge")
	}
	if height() < comp.CommitEnd {
		panic("reveal window is not open yet")
	}
	if height() >= comp.RevealEnd {
		panic("reveal window is closed")
	}
	idx, ok := findEntry(comp, entryID)
	if !ok {
		panic("unknown entry")
	}
	_ = idx
	if comp.Recused[entryID] != nil && comp.Recused[entryID][judge] {
		panic("judge recused from this entry")
	}
	if comp.Revealed[entryID] == nil {
		comp.Revealed[entryID] = make(map[address]RevealedScore)
	}
	if _, done := comp.Revealed[entryID][judge]; done {
		panic("judge already revealed for this entry")
	}
	stored := ""
	if comp.Commits[entryID] != nil {
		stored = comp.Commits[entryID][judge]
	}
	if stored == "" {
		panic("judge did not commit for this entry")
	}
	if chest.CommitHash(entryID, scores, reason, salt) != stored {
		panic("reveal does not match commit")
	}
	raw, err := chest.WeightedTotal(scores, comp.Rubric)
	if err != nil {
		panic(err.Error())
	}
	if len(reason) < 1 || len(reason) > maxReasonLen {
		panic("reason must be 1-200 characters")
	}
	comp.Revealed[entryID][judge] = RevealedScore{
		Judge:  judge,
		Scores: append([]int64(nil), scores...),
		Reason: reason,
		Raw:    raw,
		At:     height(),
	}
}

// Finalize normalises the revealed scores, ranks the entries, and fixes
// each winner's prize. Anyone may call it after the reveal deadline.
// An entry with fewer than 2 revealing, non-recused judges is unranked.
func Finalize(cur realm, compID string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	if comp.Finalised {
		panic("competition already finalised")
	}
	if height() < comp.RevealEnd {
		panic("reveal window is still open")
	}
	// Build the raw matrix [judge][entry], Missing where a judge did
	// not reveal (or recused) for that entry.
	raws := make([][]int64, len(comp.Judges))
	for j, judge := range comp.Judges {
		raws[j] = make([]int64, len(comp.Entries))
		for e, entry := range comp.Entries {
			raws[j][e] = chest.Missing
			if comp.Recused[entry.ID] != nil && comp.Recused[entry.ID][judge] {
				continue
			}
			if rev, ok := comp.Revealed[entry.ID][judge]; ok {
				raws[j][e] = rev.Raw
			}
		}
	}
	adjusted := chest.Normalise(raws)
	// Per-entry first-criterion averages, x100.
	ranked := make([]chest.RankedEntry, len(comp.Entries))
	for e, entry := range comp.Entries {
		col := make([]int64, len(comp.Judges))
		var firstSum int64
		var firstCount int64
		for j := range comp.Judges {
			col[j] = adjusted[j][e]
			if rev, ok := comp.Revealed[entry.ID][comp.Judges[j]]; ok {
				if comp.Recused[entry.ID] == nil || !comp.Recused[entry.ID][comp.Judges[j]] {
					if len(rev.Scores) > 0 {
						firstSum += rev.Scores[0]
						firstCount++
					}
				}
			}
		}
		score, count := chest.EntryScore(col)
		var firstCrit int64 = chest.Missing
		if firstCount > 0 {
			firstCrit = firstSum * 100 / int64(firstCount)
		}
		if count < 2 {
			score = chest.Missing
		}
		ranked[e] = chest.RankedEntry{
			EntryID:      entry.ID,
			Score100:     score,
			FirstCrit100: firstCrit,
			SubmittedAt:  entry.SubmittedAt,
		}
	}
	ordered := chest.RankEntries(ranked)
	rank := 0
	for _, r := range ordered {
		if r.Score100 == chest.Missing {
			continue
		}
		rank++
		idx, _ := findEntry(comp, r.EntryID)
		comp.Entries[idx].FinalScore100 = r.Score100
		comp.Entries[idx].FirstCrit100 = r.FirstCrit100
		comp.Entries[idx].Rank = rank
		if rank <= len(comp.PrizeTable) {
			comp.Entries[idx].Prize = comp.PrizeTable[rank-1]
		} else {
			comp.Entries[idx].Prize = 0
		}
	}
	// Entries that never got a rank keep FinalScore100 = Missing.
	comp.Finalised = true
	comp.FinalisedAt = height()
}

// Claim pays the winner's upfront tranche (25% of their prize). The
// caller must be a ranked winner, before the claim deadline. The state
// change is recorded before the coins are sent.
func Claim(cur realm, compID string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	if !comp.Finalised {
		panic("competition is not finalised yet")
	}
	if height() >= comp.ClaimEnd {
		panic("claim window is closed")
	}
	winner := caller(cur)
	idx := -1
	for i, e := range comp.Entries {
		if e.Builder == winner && e.Rank > 0 && e.Prize > 0 {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("caller is not a winner")
	}
	entry := &comp.Entries[idx]
	if entry.Claimed[0] {
		panic("upfront tranche already claimed")
	}
	amount := trancheAmounts(entry.Prize)[0]
	entry.Claimed[0] = true
	comp.PaidOut += amount
	totalPaid += amount
	send(cur, winner, amount)
}

// ApproveTranche records one judge's approval to release a held-back
// tranche (1 or 2) for one entry. A majority of judges must approve
// before the winner can claim it. A judge recused from the entry cannot
// approve its tranches.
func ApproveTranche(cur realm, compID string, entryID string, tranche int64) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	judge := caller(cur)
	if !isJudge(compID, judge) {
		panic("caller is not a judge")
	}
	if !comp.Finalised {
		panic("competition is not finalised yet")
	}
	if tranche < 1 || tranche > 2 {
		panic("tranche must be 1 or 2")
	}
	idx, ok := findEntry(comp, entryID)
	if !ok {
		panic("unknown entry")
	}
	entry := &comp.Entries[idx]
	if entry.Rank == 0 || entry.Prize <= 0 {
		panic("entry did not win a prize")
	}
	if comp.Recused[entryID] != nil && comp.Recused[entryID][judge] {
		panic("judge recused from this entry")
	}
	if comp.Approvals[entryID] == nil {
		comp.Approvals[entryID] = make(map[int64]map[address]bool)
	}
	if comp.Approvals[entryID][tranche] == nil {
		comp.Approvals[entryID][tranche] = make(map[address]bool)
	}
	if comp.Approvals[entryID][tranche][judge] {
		panic("judge already approved this tranche")
	}
	comp.Approvals[entryID][tranche][judge] = true
}

// trancheApproved reports whether a majority of judges approved the
// tranche for the entry.
func trancheApproved(comp *Competition, entryID string, tranche int64) bool {
	approvals := 0
	if comp.Approvals[entryID] != nil && comp.Approvals[entryID][tranche] != nil {
		approvals = len(comp.Approvals[entryID][tranche])
	}
	return approvals > len(comp.Judges)/2
}

// ClaimTranche pays a held-back tranche (1 or 2) once a majority of
// judges approved it. The caller must be the winning builder, before
// the claim deadline.
func ClaimTranche(cur realm, compID string, tranche int64) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	if !comp.Finalised {
		panic("competition is not finalised yet")
	}
	if height() >= comp.ClaimEnd {
		panic("claim window is closed")
	}
	if tranche < 1 || tranche > 2 {
		panic("tranche must be 1 or 2")
	}
	winner := caller(cur)
	idx := -1
	for i, e := range comp.Entries {
		if e.Builder == winner && e.Rank > 0 && e.Prize > 0 {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("caller is not a winner")
	}
	entry := &comp.Entries[idx]
	if entry.Claimed[tranche] {
		panic("tranche already claimed")
	}
	if !trancheApproved(comp, entry.ID, tranche) {
		panic("tranche not approved by a majority of judges")
	}
	amount := trancheAmounts(entry.Prize)[tranche]
	entry.Claimed[tranche] = true
	comp.PaidOut += amount
	totalPaid += amount
	send(cur, winner, amount)
}

// Reclaim returns what is left of a competition to the organiser, after
// the claim deadline: unclaimed prizes, unused prize slots, and tranches
// never approved. Only the organiser may call it. If the competition was
// never finalised, everything locked returns.
func Reclaim(cur realm, compID string) {
	if !cur.Previous().IsUserCall() {
		panic("only a direct user call")
	}
	comp := getComp(compID)
	if caller(cur) != comp.Organiser {
		panic("only the organiser can reclaim")
	}
	if comp.Reclaimed {
		panic("competition already reclaimed")
	}
	if height() < comp.ClaimEnd {
		panic("claim window is still open")
	}
	left := comp.Locked - comp.PaidOut
	if left <= 0 {
		panic("nothing to reclaim")
	}
	comp.Reclaimed = true
	totalRefunded += left
	send(cur, comp.Organiser, left)
}

// GetCompetition returns a copy of a competition.
func GetCompetition(compID string) Competition {
	comp := getComp(compID)
	out := *comp
	out.Judges = append([]address(nil), comp.Judges...)
	out.PrizeTable = append([]int64(nil), comp.PrizeTable...)
	out.Entries = append([]Entry(nil), comp.Entries...)
	return out
}

// ListCompetitions returns all competitions, in creation order.
func ListCompetitions() []Competition {
	out := make([]Competition, 0, competitions.Size())
	competitions.Iterate("", "", func(key string, value any) bool {
		if comp, ok := value.(*Competition); ok && comp != nil {
			c := *comp
			c.Judges = append([]address(nil), comp.Judges...)
			c.PrizeTable = append([]int64(nil), comp.PrizeTable...)
			c.Entries = append([]Entry(nil), comp.Entries...)
			out = append(out, c)
		}
		return false
	})
	return out
}

// GetEntry returns one entry of a competition.
func GetEntry(compID string, entryID string) Entry {
	comp := getComp(compID)
	idx, ok := findEntry(comp, entryID)
	if !ok {
		panic("unknown entry")
	}
	return comp.Entries[idx]
}

// GetLeaderboard returns a competition's entries in finalised rank order
// (ranked first, then unranked in submission order). Before finalising
// it returns entries in submission order.
func GetLeaderboard(compID string) []Entry {
	comp := getComp(compID)
	out := append([]Entry(nil), comp.Entries...)
	if !comp.Finalised {
		return out
	}
	ranked := make([]chest.RankedEntry, len(out))
	for i, e := range out {
		ranked[i] = chest.RankedEntry{
			EntryID:      e.ID,
			Score100:     e.FinalScore100,
			FirstCrit100: e.FirstCrit100,
			SubmittedAt:  e.SubmittedAt,
		}
	}
	ordered := chest.RankEntries(ranked)
	byID := make(map[string]Entry)
	for _, e := range out {
		byID[e.ID] = e
	}
	result := make([]Entry, 0, len(out))
	for _, r := range ordered {
		result = append(result, byID[r.EntryID])
	}
	return result
}

// GetScorecard returns one judge's full record for a competition:
// every score, their normalisation offset, and any misses.
func GetScorecard(compID string, judge address) Scorecard {
	comp := getComp(compID)
	if !isJudge(compID, judge) {
		panic("address is not a judge of this competition")
	}
	card := Scorecard{Judge: judge, MeanRaw100: chest.Missing, Offset100: chest.Missing}
	var sum int64
	var n int64
	for _, entry := range comp.Entries {
		js := JudgeScore{EntryID: entry.ID, Raw: chest.Missing, Adjusted100: chest.Missing}
		if comp.Recused[entry.ID] != nil && comp.Recused[entry.ID][judge] {
			js.Recused = true
		}
		if comp.Commits[entry.ID] != nil && comp.Commits[entry.ID][judge] != "" {
			js.Committed = true
		}
		if rev, ok := comp.Revealed[entry.ID][judge]; ok {
			js.Revealed = true
			js.Raw = rev.Raw
			sum += rev.Raw
			n++
		}
		if js.Committed && !js.Revealed {
			js.Missed = true
		}
		card.Scores = append(card.Scores, js)
	}
	if n > 0 {
		card.MeanRaw100 = sum * 100 / n
	}
	if comp.Finalised && n > 0 {
		// Recompute the global mean and this judge's adjusted scores.
		raws := make([][]int64, len(comp.Judges))
		for j, jaddr := range comp.Judges {
			raws[j] = make([]int64, len(comp.Entries))
			for e, entry := range comp.Entries {
				raws[j][e] = chest.Missing
				if comp.Recused[entry.ID] != nil && comp.Recused[entry.ID][jaddr] {
					continue
				}
				if rev, ok := comp.Revealed[entry.ID][jaddr]; ok {
					raws[j][e] = rev.Raw
				}
			}
		}
		adjusted := chest.Normalise(raws)
		var grandSum int64
		var grandCount int64
		for _, row := range raws {
			for _, v := range row {
				if v != chest.Missing {
					grandSum += v
					grandCount++
				}
			}
		}
		var globalMean int64
		if grandCount > 0 {
			globalMean = grandSum * 100 / grandCount
		}
		card.Offset100 = globalMean - card.MeanRaw100
		for j, jaddr := range comp.Judges {
			if jaddr != judge {
				continue
			}
			for e := range comp.Entries {
				card.Scores[e].Adjusted100 = adjusted[j][e]
			}
		}
	}
	return card
}

// Solvency returns the public pool audit for one competition: what was
// locked, what was paid, what is still owed, what is reclaimable, and
// whether the realm balance covers what all competitions still owe.
func Solvency(compID string) SolvencyReport {
	comp := getComp(compID)
	owed := owedTotal(comp)
	reclaimable := comp.Locked - comp.PaidOut - owed
	if height() >= comp.ClaimEnd {
		// After the claim deadline, unclaimed prizes are forfeit:
		// everything left is reclaimable by the organiser.
		reclaimable = comp.Locked - comp.PaidOut
	}
	if comp.Reclaimed {
		// Already reclaimed: nothing left to reclaim.
		reclaimable = 0
	}
	return SolvencyReport{
		CompID:       compID,
		Locked:       comp.Locked,
		Paid:         comp.PaidOut,
		Owed:         owed,
		Reclaimable:  reclaimable,
		RealmBalance: Balance(),
		Solvent:      Balance() >= totalOwedAll(),
	}
}

// Totals returns the realm-wide totals: locked, paid, refunded (ugnot).
func Totals() (locked int64, paid int64, refunded int64) {
	return totalLocked, totalPaid, totalRefunded
}

// GetPhase returns the competition's current phase.
func GetPhase(compID string) Phase {
	return phaseOf(getComp(compID))
}
