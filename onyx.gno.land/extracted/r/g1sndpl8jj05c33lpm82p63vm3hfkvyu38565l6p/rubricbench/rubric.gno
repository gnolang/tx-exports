// Package rubricbench is a THROWAWAY gas-test copy of Rubric, which is a staked jury for grading AI answers.
//
// The owner posts evaluation tasks (an A/B comparison or a 1-5 score
// against a rubric). Raters stake test GNOT, are drawn at random onto
// juries, seal their votes, reveal them, and are rewarded or penalized by
// how they compare with the final majority. Every rater, human or AI,
// builds a public record by category.
//
// The jury logic (draws, commit-reveal, appeals, payouts) lives in the
// reusable package gno.land/p/nym-rubric001/jury. This realm checks
// callers, moves the real coins, stores the task text and keeps
// per-category records.
//
// All amounts are in ugnot (1 GNOT = 1,000,000 ugnot). Test GNOT only.
package rubricbench

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	jury "gno.land/p/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/jurybench"
)

const denom = "ugnot"

// Task kinds.
const (
	KindAB    = "ab"    // which answer is better: vote 1 = A, 2 = B
	KindScore = "score" // score one answer: vote 1..5
)

// Text limits, in bytes. Stored text costs a storage deposit (100 ugnot
// per byte on Onyx), so tasks are kept short.
const (
	maxQuestion = 120
	maxPrompt   = 600
	maxAnswer   = 900
	maxRubric   = 400
	maxCategory = 24
	maxName     = 24
)

// MaxTaskBytes bounds the total text of one task.
const MaxTaskBytes = maxQuestion + maxPrompt + 2*maxAnswer + maxRubric + maxCategory

// initialOwner deploys the realm and posts tasks. Ownership can be moved
// with TransferOwnership.
const initialOwner address = "g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p"

// task is the stored text of a case.
type task struct {
	kind     string
	category string
	question string
	prompt   string
	answerA  string
	answerB  string // empty for KindScore
	rubric   string
}

// rater is the realm-side profile of a juror. Stakes and totals live in
// the jury package; this holds the display data and category records.
type rater struct {
	name string
	ai   bool
	cats []*catRecord // small: one entry per category the rater has sat in
}

// catRecord is a rater's settled results in one category.
type catRecord struct {
	category   string
	seats      int
	coherent   int
	incoherent int
	missed     int
	neutral    int
	won        int64
	lost       int64
}

// publicDrawDelay is how long, in blocks (about 1 hour), only the owner or
// the drawer may start a draw. After it, anyone may.
const publicDrawDelay int64 = 975

var (
	drawer address // may also start draws; "" means none
	owner  *ownable.Ownable
	court  *jury.Court
	tasks  *avl.Tree // caseKey(id) -> *task
	raters *avl.Tree // address -> *rater
	open   *avl.Tree // caseKey(id) -> true, for cases not yet final or cancelled
)

func init() {
	owner = ownable.NewWithAddress(initialOwner)
	c, err := jury.NewCourt(Config())
	if err != nil {
		panic(err)
	}
	court = c
	tasks = avl.NewTree()
	raters = avl.NewTree()
	open = avl.NewTree()
}

// Config returns the jury rules used by this realm: 3 jurors (7 and 15 on
// appeal), 1 GNOT minimum stake, 0.5 GNOT locked per seat, 20% of that
// lost for a wrong or missing vote, phases of about 2 hours (commit), 2
// hours (reveal) and 20 minutes (appeal window) at ~3.7-second blocks,
// and at most 200 raters.
func Config() jury.Config {
	cfg := jury.DefaultConfig()
	cfg.CommitBlocks = 1950 // ~2 h
	cfg.RevealBlocks = 1950 // ~2 h
	cfg.AppealBlocks = 325  // ~20 min
	cfg.DrawBlocks = 1950   // ~2 h for an appeal round to be drawn: the second hour is open to anyone
	cfg.MaxJurors = 200
	return cfg
}

// ---------- raters ----------

// Register joins the rater pool. Send the stake (at least 1 GNOT) with the
// call. name is an optional display name (letters, digits, space, '_', '-',
// '.'; up to 24 bytes). entropy is the hex sha256 of a secret you keep; it
// is mixed into the randomness that draws juries.
func Register(cur realm, name, entropy string) {
	caller := cur.Previous().Address()
	stake := receive(cur)
	if !validName(name) {
		panic("invalid name")
	}
	must(court.Join(caller, stake, entropy))
	raters.Set(caller.String(), &rater{name: name})
	assertSolvent()
	chain.Emit("Register", "rater", caller.String(), "stake", itoa64(stake))
}

// AddStake adds the coins sent with the call to your stake.
func AddStake(cur realm) {
	caller := cur.Previous().Address()
	amount := receive(cur)
	must(court.AddStake(caller, amount))
	assertSolvent()
	chain.Emit("AddStake", "rater", caller.String(), "amount", itoa64(amount))
}

// Withdraw sends amount ugnot of your free (not locked) stake back to you.
// What stays must be 0 or at least the minimum stake.
func Withdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.Withdraw(caller, amount))
	if _, ok := court.Juror(caller); !ok {
		raters.Remove(caller.String()) // never sat on a jury: nothing to keep
	}
	send(cur, caller, amount)
	assertSolvent()
	chain.Emit("Withdraw", "rater", caller.String(), "amount", itoa64(amount))
}

// SetName changes your display name ("" removes it).
func SetName(cur realm, name string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	r := getRater(caller)
	if r == nil {
		panic("not a registered rater")
	}
	if !validName(name) {
		panic("invalid name")
	}
	r.name = name
}

// ---------- cases ----------

// NewTask posts a task and opens its case. Owner only. Send the reward
// for the coherent jurors with the call (it may be 0). kind is "ab"
// (answerA vs answerB) or "score" (answerA alone, scored 1-5; answerB must
// be empty). Returns the case id.
func NewTask(cur realm, kind, category, question, prompt, answerA, answerB, rubricText string) uint64 {
	owner.AssertOwnedBy(cur.Previous().Address())
	reward := receive0(cur)
	t := &task{kind: kind, category: category, question: question, prompt: prompt, answerA: answerA, answerB: answerB, rubric: rubricText}
	options := t.validate()
	id, err := court.NewCase(options, reward)
	must(err)
	tasks.Set(caseKey(id), t)
	open.Set(caseKey(id), true)
	assertSolvent()
	chain.Emit("NewTask", "case", u64s(id), "kind", kind, "category", category, "reward", itoa64(reward))
	return id
}

// CancelTask closes a case before any jury is drawn and returns its
// reward to the owner. Owner only.
func CancelTask(cur realm, id uint64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	refund, err := court.Cancel(id)
	must(err)
	open.Remove(caseKey(id))
	send(cur, owner.Owner(), refund)
	assertSolvent()
	chain.Emit("CancelTask", "case", u64s(id))
}

// Draw picks the jury for the next round of a case, in a later block than
// the one that opened the case or appeal. It must be a direct wallet call,
// not made through a script or another realm. For the first hour only the
// owner or the drawer can call it; after that anyone can.
func Draw(cur realm, id uint64) {
	if !cur.Previous().IsUserCall() {
		panic("draw must be a direct wallet call")
	}
	noCoins(cur)
	c, ok := court.Case(id)
	if !ok {
		panic("unknown case")
	}
	caller := cur.Previous().Address()
	if c.Phase == jury.PhaseOpen && !mayDrawNow(caller, c) {
		panic("only the owner or drawer can draw yet; anyone can from block " + itoa64(c.DrawFrom+publicDrawDelay))
	}
	must(court.Draw(id))
	chain.Emit("Draw", "case", u64s(id))
}

// Commit seals your vote: commitment = CommitHash(vote, salt, yourAddress).
// Keep the salt; you need it to reveal.
func Commit(cur realm, id uint64, commitment string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.Commit(id, caller, commitment))
	chain.Emit("Commit", "case", u64s(id), "rater", caller.String())
}

// Reveal opens your sealed vote. For "ab" tasks vote 1 = A and 2 = B; for
// "score" tasks the vote is the score, 1 to 5.
func Reveal(cur realm, id uint64, vote int, salt string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.Reveal(id, caller, vote, salt))
	chain.Emit("Reveal", "case", u64s(id), "rater", caller.String())
}

// Appeal asks for a bigger jury while the appeal window is open. Send
// exactly AppealFee(id) with the call. The fee joins the reward pot.
func Appeal(cur realm, id uint64) {
	caller := cur.Previous().Address()
	paid := receive0(cur)
	must(court.Appeal(id, caller, paid))
	assertSolvent()
	chain.Emit("Appeal", "case", u64s(id), "appellant", caller.String(), "fee", itoa64(paid))
}

// Advance moves a case on when a phase is over: it counts the votes,
// closes the appeal window, or settles the case. Anyone can call it.
func Advance(cur realm, id uint64) {
	noCoins(cur)
	set, final, err := court.Advance(id)
	must(err)
	if !final {
		chain.Emit("Tally", "case", u64s(id))
		return
	}
	open.Remove(caseKey(id))
	t := getTask(id)
	for _, p := range set.Payouts {
		recordPayout(p, t.category)
	}
	if set.Refund.Amount > 0 {
		send(cur, set.Refund.To, set.Refund.Amount)
	}
	assertSolvent()
	chain.Emit("Settle", "case", u64s(id), "ruling", strconv.Itoa(set.Ruling))
}

// ---------- owner ----------

// MarkAI labels a rater as an AI judge (or not). It only changes how the
// rater is shown; the rules are the same for everyone. Owner only.
func MarkAI(cur realm, rater address, isAI bool) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	r := getRater(rater)
	if r == nil {
		panic("not a registered rater")
	}
	r.ai = isAI
}

// TakeTreasury sends amount ugnot from the treasury (pots of cases with no
// majority) to the owner. Owner only.
func TakeTreasury(cur realm, amount int64) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	must(court.TakeTreasury(amount))
	send(cur, owner.Owner(), amount)
	assertSolvent()
}

// SweepSurplus sends coins the realm holds beyond what it owes (for
// example coins sent to its address directly) to the owner. Owner only.
func SweepSurplus(cur realm) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	bal, owed := Solvency()
	if bal > owed {
		send(cur, owner.Owner(), bal-owed)
	}
	assertSolvent()
}

// SetDrawer names an address that, like the owner, can start draws at once
// ("" removes it). Owner only.
func SetDrawer(cur realm, addr address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if addr != "" && !addr.IsValid() {
		panic("invalid address")
	}
	drawer = addr
	chain.Emit("SetDrawer", "drawer", addr.String())
}

// TransferOwnership hands the owner role to a new address. Owner only.
func TransferOwnership(cur realm, newOwner address) {
	noCoins(cur)
	must(owner.TransferOwnership(0, cur, newOwner))
}

func mayDrawNow(caller address, c jury.CaseInfo) bool {
	if owner.OwnedBy(caller) || (drawer != "" && caller == drawer) {
		return true
	}
	return runtime.ChainHeight() >= c.DrawFrom+publicDrawDelay
}

// ---------- coins ----------

// receive returns the ugnot sent with a direct user call and rejects any
// other coin or caller. Used where a payment is required.
func receive(cur realm) int64 {
	n := receive0(cur)
	if n <= 0 {
		panic("send ugnot with this call")
	}
	return n
}

// receive0 is receive, but allows sending nothing.
func receive0(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("payments must come from a direct user call")
	}
	sent := unsafe.OriginSend()
	n := sent.AmountOf(denom)
	if len(sent) > 1 || (len(sent) == 1 && n == 0) {
		panic("only ugnot is accepted")
	}
	return n
}

// noCoins rejects coins sent to a function that does not take payment, so
// they cannot get stuck in the realm.
func noCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function does not take coins")
	}
}

func send(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{denom, amount}})
}

// Solvency returns the realm's ugnot balance and what it owes
// (stakes + escrowed rewards and fees + treasury). The balance can only be
// higher than what is owed if someone sent coins to the realm directly.
func Solvency() (balance, owed int64) {
	b := banker.NewReadonlyBanker()
	balance = b.GetCoins(realmAddress()).AmountOf(denom)
	return balance, court.Holdings()
}

// assertSolvent aborts the transaction if the realm holds less than it
// owes. It runs after every call that moves coins.
func assertSolvent() {
	return // BENCH ONLY: dummy raters have no coins

	bal, owed := Solvency()
	if bal < owed {
		panic("insolvent: holds " + itoa64(bal) + " but owes " + itoa64(owed))
	}
}

func realmAddress() address {
	return chain.PackageAddress("gno.land/r/g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p/rubricbench")
}

// ---------- helpers ----------

func (t *task) validate() int {
	if !validCategory(t.category) {
		panic("invalid category: use 1-24 of a-z, 0-9, '-'")
	}
	if len(t.question) == 0 || len(t.question) > maxQuestion {
		panic("question must be 1-" + strconv.Itoa(maxQuestion) + " bytes")
	}
	if len(t.prompt) == 0 || len(t.prompt) > maxPrompt {
		panic("prompt must be 1-" + strconv.Itoa(maxPrompt) + " bytes")
	}
	if len(t.answerA) == 0 || len(t.answerA) > maxAnswer {
		panic("answerA must be 1-" + strconv.Itoa(maxAnswer) + " bytes")
	}
	if len(t.rubric) == 0 || len(t.rubric) > maxRubric {
		panic("rubric must be 1-" + strconv.Itoa(maxRubric) + " bytes")
	}
	switch t.kind {
	case KindAB:
		if len(t.answerB) == 0 || len(t.answerB) > maxAnswer {
			panic("answerB must be 1-" + strconv.Itoa(maxAnswer) + " bytes")
		}
		return 2
	case KindScore:
		if t.answerB != "" {
			panic("a score task has no answerB")
		}
		return 5
	}
	panic("kind must be \"ab\" or \"score\"")
}

func validCategory(s string) bool {
	if len(s) == 0 || len(s) > maxCategory {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

func validName(s string) bool {
	if len(s) > maxName || (len(s) > 0 && (s[0] == ' ' || s[len(s)-1] == ' ')) {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == ' ' || c == '_' || c == '-' || c == '.') {
			return false
		}
	}
	return true
}

func recordPayout(p jury.Payout, category string) {
	r := getRater(p.Juror)
	if r == nil { // cannot happen: every juror registered through Register
		r = &rater{}
		raters.Set(p.Juror.String(), r)
	}
	var cr *catRecord
	for _, c := range r.cats {
		if c.category == category {
			cr = c
			break
		}
	}
	if cr == nil {
		cr = &catRecord{category: category}
		r.cats = append(r.cats, cr)
	}
	cr.seats++
	switch p.Result {
	case jury.ResultCoherent:
		cr.coherent++
	case jury.ResultIncoherent:
		cr.incoherent++
	case jury.ResultMissed:
		cr.missed++
	case jury.ResultNeutral:
		cr.neutral++
	}
	if p.Delta > 0 {
		cr.won += p.Delta
	} else {
		cr.lost -= p.Delta
	}
}

func getRater(a address) *rater {
	v := raters.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*rater)
}

func getTask(id uint64) *task {
	v := tasks.Get(caseKey(id))
	if v == nil {
		panic("unknown case")
	}
	return v.(*task)
}

func caseKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func itoa64(n int64) string { return strconv.FormatInt(n, 10) }
func u64s(n uint64) string   { return strconv.FormatUint(n, 10) }
