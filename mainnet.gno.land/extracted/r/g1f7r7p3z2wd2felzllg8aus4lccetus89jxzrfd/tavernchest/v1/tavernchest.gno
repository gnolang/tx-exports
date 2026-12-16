// Package tavernchest runs judged prize competitions with the prize money
// locked in public.
//
// An organiser locks the whole prize pool when creating a competition.
// Builders submit entries. A fixed judge panel scores each entry on a
// weighted rubric with commit-reveal, a public reason per score, conflict
// recusal and judge normalisation. Anyone can finalise after the reveal
// deadline; winners then claim. After the lock, coins leave the realm only
// through Claim, ClaimTranche and Reclaim. There is no admin, no pause and
// no withdrawal.
//
// Unofficial community project; not affiliated with or endorsed by the
// gno.land core team.
package tavernchest

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1f7r7p3z2wd2felzllg8aus4lccetus89jxzrfd/chest/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom = "ugnot"

	MinJudges           = 2
	MaxJudges           = 7
	MaxPrizes           = 16
	MaxEntries          = 64
	MaxTitle            = 80
	MaxRepo             = 200
	MaxRealmPath        = 120
	MaxReason           = 280
	MaxSalt             = 128
	MaxPrize      int64 = 1_000_000_000_000_000 // per rank, in ugnot
	MaxDeadline   int64 = 1_000_000_000         // block height bound, keeps sums safe
	MaxTrancheGap int64 = 100_000_000           // blocks per checkpoint window
)

// Part states for each slot's three parts (upfront, checkpoint 1, checkpoint 2).
const (
	partOwed      = 0
	partPaid      = 1
	partReclaimed = 2
)

// Entry is one submission.
type Entry struct {
	ID        int
	Submitter address
	Title     string
	Repo      string
	RealmPath string
	Height    int64
}

// Reveal is one judge's revealed scores for one entry.
type Reveal struct {
	Scores   []int
	Reason   string
	Raw      int64 // fixed point
	Adjusted int64 // fixed point, set at finalisation
	Counted  bool  // true if the sheet counted toward a ranked or unranked score
	Height   int64
}

// Slot is one row of the prize table after finalisation.
type Slot struct {
	Rank      int
	Amount    int64
	Entry     int // 0 when no eligible entry took this rank
	Winner    address
	Parts     [3]int64
	State     [3]int
	Approvals [2][]address // judges approving checkpoint 1 and checkpoint 2
}

// Payout is one coin movement out of the realm.
type Payout struct {
	Kind   string // "claim", "tranche 1", "tranche 2", "reclaim"
	Rank   int    // 0 for reclaim
	To     address
	Amount int64
	Height int64
}

// Competition is one locked prize competition.
type Competition struct {
	ID            int
	Organiser     address
	Title         string
	Rubric        chest.Rubric
	Judges        []address
	Prizes        []int64
	SubmitBy      int64
	CommitBy      int64
	RevealBy      int64
	ClaimBy       int64
	TrancheWindow int64 // 0 means the whole prize is paid upfront
	CreatedAt     int64

	Locked    int64
	Paid      int64
	Reclaimed int64

	Entries  []*Entry
	commits  *avl.Tree // judge/entry -> hash
	reveals  *avl.Tree // judge/entry -> *Reveal
	recusals *avl.Tree // judge/entry -> height

	Finalized   bool
	FinalizedAt int64
	Results     []chest.Result
	Stats       []chest.JudgeStat
	Grand       int64
	Slots       []*Slot
	Payouts     []Payout
}

var (
	competitions = avl.NewTree() // padded ID -> *Competition
	lastID       int
	selfAddr     address
	selfPkgPath  string
	totalLocked  int64
	totalPaid    int64
	totalBack    int64
)

func init(cur realm) {
	selfAddr = cur.Address()
	selfPkgPath = cur.PkgPath()
}

// ---------------------------------------------------------------------------
// Transactions

// CreateCompetition locks a prize pool and opens a competition. The caller
// becomes the organiser and must send exactly the prize-table total in
// ugnot.
//
//   - criteria and weights: comma-separated, e.g. "Clarity,Setup,Design"
//     and "40,30,30"; weights add up to 100.
//   - judges: comma-separated addresses, 2 to 7.
//   - prizes: comma-separated ugnot amounts per rank, highest first.
//   - submitBy < commitBy < revealBy < claimBy: block heights.
//   - trancheWindow: 0 pays every prize upfront. Otherwise 25% is upfront
//     and the rest is held back for two checkpoints, each trancheWindow
//     blocks long, starting at claimBy.
func CreateCompetition(cur realm, title, criteria, weights, judges, prizes string,
	submitBy, commitBy, revealBy, claimBy, trancheWindow int64,
) int {
	assertDirect(cur)
	organiser := cur.Previous().Address()
	now := runtime.ChainHeight()

	title = checkLine(title, MaxTitle, "title")
	rubric, err := chest.ParseRubric(criteria, weights)
	if err != nil {
		panic(err)
	}
	panel := parseJudges(judges)
	table, total := parsePrizes(prizes)

	if !(now < submitBy && submitBy < commitBy && commitBy < revealBy && revealBy < claimBy && claimBy <= MaxDeadline) {
		panic("deadlines must be block heights in the future, in order: submission < commit < reveal < claim")
	}
	if trancheWindow < 0 || trancheWindow > MaxTrancheGap {
		panic("trancheWindow must be from 0 to " + strconv.FormatInt(MaxTrancheGap, 10) + " blocks")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != total {
		panic(ufmt.Sprintf("send exactly %d%s, the prize table total", total, Denom))
	}

	lastID++
	c := &Competition{
		ID:            lastID,
		Organiser:     organiser,
		Title:         title,
		Rubric:        rubric,
		Judges:        panel,
		Prizes:        table,
		SubmitBy:      submitBy,
		CommitBy:      commitBy,
		RevealBy:      revealBy,
		ClaimBy:       claimBy,
		TrancheWindow: trancheWindow,
		CreatedAt:     now,
		Locked:        total,
		commits:       avl.NewTree(),
		reveals:       avl.NewTree(),
		recusals:      avl.NewTree(),
	}
	competitions.Set(idKey(c.ID), c)
	totalLocked += total
	chain.Emit("CompetitionCreated", "id", strconv.Itoa(c.ID), "locked", strconv.FormatInt(total, 10))
	return c.ID
}

// Submit adds an entry. Anyone but a judge can submit, once per address,
// until the submission deadline. realmPath is optional.
func Submit(cur realm, competition int, title, repo, realmPath string) int {
	caller := cur.Previous().Address()
	c := mustGet(competition)
	if runtime.ChainHeight() > c.SubmitBy {
		panic("submissions are closed")
	}
	if c.isJudge(caller) {
		panic("judges can't submit entries")
	}
	if len(c.Entries) >= MaxEntries {
		panic("this competition is full")
	}
	for _, e := range c.Entries {
		if e.Submitter == caller {
			panic("this address already has an entry")
		}
	}
	title = checkLine(title, MaxTitle, "title")
	repo = checkURL(repo)
	realmPath = strings.TrimSpace(realmPath)
	if realmPath != "" {
		if len(realmPath) > MaxRealmPath || !strings.HasPrefix(realmPath, "gno.land/") || strings.ContainsAny(realmPath, " \t\r\n") {
			panic("realmPath must start with gno.land/ and have no spaces")
		}
	}
	e := &Entry{
		ID:        len(c.Entries) + 1,
		Submitter: caller,
		Title:     title,
		Repo:      repo,
		RealmPath: realmPath,
		Height:    runtime.ChainHeight(),
	}
	c.Entries = append(c.Entries, e)
	chain.Emit("EntrySubmitted", "competition", strconv.Itoa(c.ID), "entry", strconv.Itoa(e.ID))
	return e.ID
}

// DeclareConflict recuses the calling judge from one entry. It is public
// and final, and it drops any commitment the judge made for that entry.
func DeclareConflict(cur realm, competition, entry int) {
	judge := cur.Previous().Address()
	c := mustGet(competition)
	c.mustJudge(judge)
	c.mustEntry(entry)
	if runtime.ChainHeight() > c.CommitBy {
		panic("conflicts must be declared before the commit deadline")
	}
	k := sheetKey(judge, entry)
	if c.recusals.Has(k) {
		panic("already recused from this entry")
	}
	c.recusals.Set(k, runtime.ChainHeight())
	c.commits.Remove(k)
	chain.Emit("ConflictDeclared", "competition", strconv.Itoa(c.ID), "entry", strconv.Itoa(entry), "judge", judge.String())
}

// CommitScores stores the hash of a judge's scores, reason and salt for one
// entry. Compute the hash with CommitHash. A judge can replace their
// commitment until the commit deadline.
func CommitScores(cur realm, competition, entry int, hash string) {
	judge := cur.Previous().Address()
	c := mustGet(competition)
	c.mustJudge(judge)
	c.mustEntry(entry)
	if runtime.ChainHeight() > c.CommitBy {
		panic("the commit phase is over")
	}
	k := sheetKey(judge, entry)
	if c.recusals.Has(k) {
		panic("you recused yourself from this entry")
	}
	if !isHash(hash) {
		panic("hash must be 64 lowercase hex characters")
	}
	c.commits.Set(k, hash)
	chain.Emit("ScoresCommitted", "competition", strconv.Itoa(c.ID), "entry", strconv.Itoa(entry), "judge", judge.String())
}

// RevealScores opens a judge's commitment. scores is comma-separated, one
// whole number from 0 to 10 per criterion, in rubric order. reason is one
// public line. Reveals are accepted after the commit deadline and up to the
// reveal deadline.
func RevealScores(cur realm, competition, entry int, scores, reason, salt string) {
	judge := cur.Previous().Address()
	c := mustGet(competition)
	c.mustJudge(judge)
	c.mustEntry(entry)
	now := runtime.ChainHeight()
	if now <= c.CommitBy {
		panic("reveals open after the commit deadline")
	}
	if now > c.RevealBy {
		panic("the reveal phase is over")
	}
	k := sheetKey(judge, entry)
	if c.recusals.Has(k) {
		panic("you recused yourself from this entry")
	}
	stored := c.commits.Get(k)
	if stored == nil {
		panic("no commitment for this entry")
	}
	if c.reveals.Has(k) {
		panic("already revealed")
	}
	parsed, err := c.Rubric.ParseScores(scores)
	if err != nil {
		panic(err)
	}
	if len(salt) > MaxSalt {
		panic("salt is too long")
	}
	if chest.CommitHash(entry, parsed, reason, salt) != stored.(string) {
		panic("reveal doesn't match the commitment")
	}
	// The published reason is exactly the committed one, so it is checked
	// as-is, not trimmed.
	if reason != strings.TrimSpace(reason) {
		panic("reason must not start or end with spaces")
	}
	checkLine(reason, MaxReason, "reason")
	c.reveals.Set(k, &Reveal{
		Scores: parsed,
		Reason: reason,
		Raw:    c.Rubric.Raw(parsed),
		Height: now,
	})
	chain.Emit("ScoresRevealed", "competition", strconv.Itoa(c.ID), "entry", strconv.Itoa(entry), "judge", judge.String())
}

// Finalize ranks the entries and fixes each prize slot. Anyone can call it
// once the reveal deadline has passed.
func Finalize(cur realm, competition int) {
	c := mustGet(competition)
	if runtime.ChainHeight() <= c.RevealBy {
		panic("finalize opens after the reveal deadline")
	}
	if c.Finalized {
		panic("already finalized")
	}
	c.finalize()
}

// Claim pays the upfront part of the prize at rank to its winner, before
// the claim deadline.
func Claim(cur realm, competition, rank int) {
	assertDirect(cur)
	caller := cur.Previous().Address()
	c := mustGet(competition)
	now := runtime.ChainHeight()
	if !c.Finalized {
		if now <= c.RevealBy {
			panic("claims open after the reveal deadline")
		}
		c.finalize()
	}
	if now > c.ClaimBy {
		panic("the claim window is over")
	}
	s := c.mustWinnerSlot(rank, caller)
	c.pay(cur, s, 0, caller, "claim")
}

// ApproveTranche records a judge's vote to release checkpoint 1 or 2 of
// the prize at rank. Votes are open during that checkpoint's window.
func ApproveTranche(cur realm, competition, rank, checkpoint int) {
	judge := cur.Previous().Address()
	c := mustGet(competition)
	c.mustJudge(judge)
	s := c.mustTrancheSlot(rank, checkpoint)
	for _, a := range s.Approvals[checkpoint-1] {
		if a == judge {
			panic("already approved")
		}
	}
	s.Approvals[checkpoint-1] = append(s.Approvals[checkpoint-1], judge)
	chain.Emit("TrancheApproved", "competition", strconv.Itoa(c.ID), "rank", strconv.Itoa(rank),
		"checkpoint", strconv.Itoa(checkpoint), "judge", judge.String())
}

// ClaimTranche pays checkpoint 1 or 2 of the prize at rank to its winner,
// once a majority of the judge panel approved it, during that checkpoint's
// window.
func ClaimTranche(cur realm, competition, rank, checkpoint int) {
	assertDirect(cur)
	caller := cur.Previous().Address()
	c := mustGet(competition)
	s := c.mustTrancheSlot(rank, checkpoint)
	if s.Winner != caller {
		panic("only the winner can claim this prize")
	}
	if len(s.Approvals[checkpoint-1])*2 <= len(c.Judges) {
		panic("a majority of judges hasn't approved this checkpoint yet")
	}
	c.pay(cur, s, checkpoint, caller, "tranche "+strconv.Itoa(checkpoint))
}

// Reclaim returns to the organiser everything that can no longer be paid:
// prize slots no eligible entry took, upfront parts unclaimed by the claim
// deadline, and tranches still unpaid when their checkpoint window closed.
// It can be called again as more becomes reclaimable.
func Reclaim(cur realm, competition int) int64 {
	assertDirect(cur)
	caller := cur.Previous().Address()
	c := mustGet(competition)
	if caller != c.Organiser {
		panic("only the organiser can reclaim")
	}
	now := runtime.ChainHeight()
	if now <= c.ClaimBy {
		panic("reclaim opens after the claim deadline")
	}
	if !c.Finalized {
		c.finalize()
	}
	var amount int64
	for _, s := range c.Slots {
		for p := 0; p < 3; p++ {
			if s.State[p] != partOwed || s.Parts[p] == 0 {
				continue
			}
			if p > 0 && now <= c.checkpointClose(p) {
				continue
			}
			s.State[p] = partReclaimed
			amount += s.Parts[p]
		}
	}
	if amount == 0 {
		panic("nothing to reclaim right now")
	}
	c.Reclaimed += amount
	totalBack += amount
	c.Payouts = append(c.Payouts, Payout{Kind: "reclaim", To: caller, Amount: amount, Height: now})
	chain.Emit("Reclaimed", "competition", strconv.Itoa(c.ID), "amount", strconv.FormatInt(amount, 10))
	send(cur, caller, amount)
	return amount
}

// ---------------------------------------------------------------------------
// Read functions

// CommitHash returns the commitment for a judge's scores, reason and salt.
// Querying it sends your salt to the node you query; for real judging,
// compute it offline (see the :guide page).
func CommitHash(entry int, scores, reason, salt string) string {
	parts := strings.Split(scores, ",")
	parsed := make([]int, len(parts))
	for i, p := range parts {
		v, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil {
			panic("scores must be comma-separated whole numbers")
		}
		parsed[i] = v
	}
	return chest.CommitHash(entry, parsed, reason, salt)
}

// Solvency reports whether the realm holds at least what it still owes
// across all competitions.
func Solvency() (ok bool, balance int64, owed int64) {
	balance = banker.NewReadonlyBanker().GetCoins(selfAddr).AmountOf(Denom)
	owed = totalLocked - totalPaid - totalBack
	return balance >= owed, balance, owed
}

// GetCompetition returns a competition's settings and state as JSON.
func GetCompetition(competition int) string {
	c := mustGet(competition)
	var b strings.Builder
	b.WriteString("{")
	jsonInt(&b, "id", int64(c.ID), false)
	jsonStr(&b, "title", c.Title, true)
	jsonStr(&b, "organiser", c.Organiser.String(), true)
	jsonStr(&b, "phase", c.Phase(), true)
	b.WriteString(`,"criteria":[`)
	for i, cr := range c.Rubric {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{")
		jsonStr(&b, "name", cr.Name, false)
		jsonInt(&b, "weight", int64(cr.Weight), true)
		b.WriteString("}")
	}
	b.WriteString(`],"judges":[`)
	for i, j := range c.Judges {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Quote(j.String()))
	}
	b.WriteString(`],"prizes":[`)
	for i, p := range c.Prizes {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.FormatInt(p, 10))
	}
	b.WriteString("]")
	jsonInt(&b, "submitBy", c.SubmitBy, true)
	jsonInt(&b, "commitBy", c.CommitBy, true)
	jsonInt(&b, "revealBy", c.RevealBy, true)
	jsonInt(&b, "claimBy", c.ClaimBy, true)
	jsonInt(&b, "trancheWindow", c.TrancheWindow, true)
	jsonInt(&b, "entries", int64(len(c.Entries)), true)
	jsonInt(&b, "locked", c.Locked, true)
	jsonInt(&b, "paid", c.Paid, true)
	jsonInt(&b, "reclaimed", c.Reclaimed, true)
	jsonInt(&b, "owed", c.Owed(), true)
	b.WriteString("}")
	return b.String()
}

// GetLeaderboard returns the final standings as JSON. It is empty until
// the competition is finalized.
func GetLeaderboard(competition int) string {
	c := mustGet(competition)
	var b strings.Builder
	b.WriteString("[")
	for i, r := range c.Results {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString("{")
		jsonInt(&b, "entry", int64(r.Entry), false)
		jsonInt(&b, "rank", int64(r.Rank), true)
		jsonInt(&b, "score", r.Score, true)
		jsonInt(&b, "judges", int64(r.Judges), true)
		jsonInt(&b, "prize", c.prizeForEntry(r.Entry), true)
		b.WriteString("}")
	}
	b.WriteString("]")
	return b.String()
}

// GetScorecard returns one judge's revealed scores, misses and recusals as
// JSON.
func GetScorecard(competition int, judge address) string {
	c := mustGet(competition)
	c.mustJudge(judge)
	var b strings.Builder
	b.WriteString("{")
	jsonStr(&b, "judge", judge.String(), false)
	jsonInt(&b, "offset", c.offsetOf(judge), true)
	b.WriteString(`,"sheets":[`)
	n := 0
	for _, e := range c.Entries {
		k := sheetKey(judge, e.ID)
		status, rv := c.sheetStatus(k)
		if n > 0 {
			b.WriteString(",")
		}
		n++
		b.WriteString("{")
		jsonInt(&b, "entry", int64(e.ID), false)
		jsonStr(&b, "status", status, true)
		if rv != nil {
			jsonInt(&b, "raw", rv.Raw, true)
			jsonInt(&b, "adjusted", rv.Adjusted, true)
			jsonStr(&b, "reason", rv.Reason, true)
		}
		b.WriteString("}")
	}
	b.WriteString("]}")
	return b.String()
}

// ---------------------------------------------------------------------------
// Competition helpers

// Phase names where the competition stands at the current height.
func (c *Competition) Phase() string {
	now := runtime.ChainHeight()
	switch {
	case now <= c.SubmitBy:
		return "submissions open"
	case now <= c.CommitBy:
		return "judges committing"
	case now <= c.RevealBy:
		return "judges revealing"
	case !c.Finalized:
		return "ready to finalize"
	case now <= c.ClaimBy:
		return "claims open"
	case c.TrancheWindow > 0 && now <= c.checkpointClose(2):
		return "checkpoints open"
	default:
		return "closed"
	}
}

// Owed is what the realm still holds for this competition.
func (c *Competition) Owed() int64 {
	return c.Locked - c.Paid - c.Reclaimed
}

func (c *Competition) finalize() {
	ids := make([]int, len(c.Entries))
	for i, e := range c.Entries {
		ids[i] = e.ID
	}
	sheets := []chest.Sheet{}
	keys := []string{}
	for _, j := range c.Judges {
		for _, e := range c.Entries {
			k := sheetKey(j, e.ID)
			v := c.reveals.Get(k)
			if v == nil || c.recusals.Has(k) {
				continue
			}
			rv := v.(*Reveal)
			sheets = append(sheets, chest.Sheet{Judge: j.String(), Entry: e.ID, Raw: rv.Raw, First: rv.Scores[0]})
			keys = append(keys, k)
		}
	}
	adjusted, stats, grand := chest.Normalize(sheets)
	for i, k := range keys {
		rv := c.reveals.Get(k).(*Reveal)
		rv.Adjusted = adjusted[i]
		rv.Counted = true
	}
	c.Results = chest.Rank(ids, sheets, adjusted)
	c.Stats = stats
	c.Grand = grand

	tranches := c.TrancheWindow > 0
	c.Slots = make([]*Slot, len(c.Prizes))
	for i, amount := range c.Prizes {
		s := &Slot{Rank: i + 1, Amount: amount}
		for _, r := range c.Results {
			if r.Ranked && r.Rank == i+1 {
				s.Entry = r.Entry
				s.Winner = c.Entries[r.Entry-1].Submitter
			}
		}
		if s.Entry != 0 {
			s.Parts[0], s.Parts[1], s.Parts[2] = chest.Split(amount, tranches)
		} else {
			s.Parts[0] = amount // no eligible entry: returned through Reclaim
		}
		c.Slots[i] = s
	}
	c.Finalized = true
	c.FinalizedAt = runtime.ChainHeight()
	chain.Emit("Finalized", "competition", strconv.Itoa(c.ID))
}

// pay marks one part paid, then sends it. State changes come first.
func (c *Competition) pay(cur realm, s *Slot, part int, to address, kind string) {
	if s.State[part] != partOwed || s.Parts[part] == 0 {
		panic("nothing to claim here: already paid, reclaimed or empty")
	}
	amount := s.Parts[part]
	s.State[part] = partPaid
	c.Paid += amount
	totalPaid += amount
	c.Payouts = append(c.Payouts, Payout{Kind: kind, Rank: s.Rank, To: to, Amount: amount, Height: runtime.ChainHeight()})
	chain.Emit("Paid", "competition", strconv.Itoa(c.ID), "rank", strconv.Itoa(s.Rank),
		"kind", kind, "amount", strconv.FormatInt(amount, 10))
	send(cur, to, amount)
}

func (c *Competition) mustWinnerSlot(rank int, caller address) *Slot {
	if rank < 1 || rank > len(c.Slots) {
		panic("no prize at that rank")
	}
	s := c.Slots[rank-1]
	if s.Entry == 0 || s.Winner != caller {
		panic("only the winner can claim this prize")
	}
	return s
}

func (c *Competition) mustTrancheSlot(rank, checkpoint int) *Slot {
	if c.TrancheWindow == 0 {
		panic("this competition pays prizes upfront, with no tranches")
	}
	if checkpoint != 1 && checkpoint != 2 {
		panic("checkpoint must be 1 or 2")
	}
	if !c.Finalized {
		panic("not finalized yet")
	}
	now := runtime.ChainHeight()
	if now <= c.checkpointOpen(checkpoint) || now > c.checkpointClose(checkpoint) {
		panic(ufmt.Sprintf("checkpoint %d is open from block %d to block %d", checkpoint,
			c.checkpointOpen(checkpoint)+1, c.checkpointClose(checkpoint)))
	}
	if rank < 1 || rank > len(c.Slots) || c.Slots[rank-1].Entry == 0 {
		panic("no winner at that rank")
	}
	return c.Slots[rank-1]
}

// Checkpoint k's window runs over the block heights (open, close].
func (c *Competition) checkpointOpen(k int) int64 {
	return c.ClaimBy + int64(k-1)*c.TrancheWindow
}

func (c *Competition) checkpointClose(k int) int64 {
	return c.ClaimBy + int64(k)*c.TrancheWindow
}

func (c *Competition) isJudge(a address) bool {
	for _, j := range c.Judges {
		if j == a {
			return true
		}
	}
	return false
}

func (c *Competition) mustJudge(a address) {
	if !c.isJudge(a) {
		panic("only a judge on this competition's panel can do this")
	}
}

func (c *Competition) mustEntry(entry int) {
	if entry < 1 || entry > len(c.Entries) {
		panic("no such entry")
	}
}

func (c *Competition) offsetOf(judge address) int64 {
	for _, s := range c.Stats {
		if s.Judge == judge.String() {
			return s.Offset
		}
	}
	return 0
}

func (c *Competition) prizeForEntry(entry int) int64 {
	for _, s := range c.Slots {
		if s.Entry == entry {
			return s.Amount
		}
	}
	return 0
}

// sheetStatus describes one judge/entry pair: "recused", "revealed",
// "committed", "missed" (committed, never revealed) or "none".
func (c *Competition) sheetStatus(k string) (string, *Reveal) {
	if c.recusals.Has(k) {
		return "recused", nil
	}
	if v := c.reveals.Get(k); v != nil {
		return "revealed", v.(*Reveal)
	}
	if c.commits.Has(k) {
		if runtime.ChainHeight() > c.RevealBy {
			return "missed", nil
		}
		return "committed", nil
	}
	return "none", nil
}

// ---------------------------------------------------------------------------
// Package helpers

// assertDirect allows only a direct call from a user's address
// (gnokey maketx call), never one routed through another realm or a
// maketx run script. A user call is the only frame whose realm has no
// package path, so if the frame right before this realm is one, no code
// sits between the signer and this function. This is the same guard the
// core r/gnops/valopers realm uses for paid calls.
func assertDirect(cur realm) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("call this function directly from your address")
	}
}

func send(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.Coins{{Denom, amount}})
}

func mustGet(id int) *Competition {
	v := competitions.Get(idKey(id))
	if v == nil {
		panic("no such competition")
	}
	return v.(*Competition)
}

func parseJudges(s string) []address {
	parts := strings.Split(s, ",")
	if len(parts) < MinJudges || len(parts) > MaxJudges {
		panic(ufmt.Sprintf("the panel needs %d to %d judges", MinJudges, MaxJudges))
	}
	out := make([]address, 0, len(parts))
	for _, p := range parts {
		a := address(strings.TrimSpace(p))
		if !a.IsValid() {
			panic("invalid judge address: " + strings.TrimSpace(p))
		}
		for _, x := range out {
			if x == a {
				panic("judge listed twice: " + a.String())
			}
		}
		out = append(out, a)
	}
	return out
}

func parsePrizes(s string) ([]int64, int64) {
	parts := strings.Split(s, ",")
	if strings.TrimSpace(s) == "" || len(parts) > MaxPrizes {
		panic(ufmt.Sprintf("the prize table needs 1 to %d amounts", MaxPrizes))
	}
	out := make([]int64, len(parts))
	var total int64
	for i, p := range parts {
		v, err := strconv.ParseInt(strings.TrimSpace(p), 10, 64)
		if err != nil || v <= 0 || v > MaxPrize {
			panic("each prize must be a positive whole number of ugnot")
		}
		if i > 0 && v > out[i-1] {
			panic("prizes must be listed highest first")
		}
		out[i] = v
		total += v
	}
	return out, total
}

func checkLine(s string, max int, field string) string {
	s = strings.TrimSpace(s)
	if s == "" || len(s) > max || strings.ContainsAny(s, "\r\n") {
		panic(ufmt.Sprintf("%s must be one line of 1 to %d characters", field, max))
	}
	return s
}

func checkURL(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > MaxRepo || !strings.HasPrefix(s, "https://") || len(s) <= len("https://") ||
		strings.ContainsAny(s, " \t\r\n<>\"'`") {
		panic("repo must be an https:// link with no spaces")
	}
	return s
}

func isHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, ch := range s {
		if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f') {
			return false
		}
	}
	return true
}

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func sheetKey(judge address, entry int) string {
	return judge.String() + "/" + strconv.Itoa(entry)
}

func jsonStr(b *strings.Builder, k, v string, comma bool) {
	if comma {
		b.WriteString(",")
	}
	b.WriteString(strconv.Quote(k) + ":" + strconv.Quote(v))
}

func jsonInt(b *strings.Builder, k string, v int64, comma bool) {
	if comma {
		b.WriteString(",")
	}
	b.WriteString(strconv.Quote(k) + ":" + strconv.FormatInt(v, 10))
}
