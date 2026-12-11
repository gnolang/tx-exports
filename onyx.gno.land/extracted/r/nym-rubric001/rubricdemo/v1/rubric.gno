// Package rubric is a staked jury for grading AI answers.
//
// Anyone can post an evaluation task (an A/B comparison or a 1-5 score
// against a rubric; as plain text, a chat conversation or an image with its
// sha256) and fund its reward. The owner or a moderator approves it before a
// jury sees it. The owner can also post directly. Raters stake test GNOT, are drawn at random onto
// juries, seal their votes, reveal them, and are rewarded or penalized by
// how they compare with the final majority. Every rater, human or AI,
// builds a public record by category.
//
// The jury logic (draws, commit-reveal, appeals, payouts) lives in the
// reusable package gno.land/p/nym-rubric001/jury/v2. This realm checks
// callers, moves the real coins, stores the task text and keeps
// per-category records.
//
// All amounts are in ugnot (1 GNOT = 1,000,000 ugnot). Test GNOT only.
package rubricdemo

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nym-rubric001/jury/v2"
)

const denom = "ugnot"

// Task kinds.
const (
	KindAB    = "ab"    // which answer is better: vote 1 = A, 2 = B
	KindScore = "score" // score one answer: vote 1..5
	KindRank  = "rank"  // put 3 or 4 answers in order: the vote is an ordering number, see jury.PermutationOf
)

// Text limits, in bytes. Stored text costs a storage deposit (100 ugnot
// per byte on Onyx), so tasks are kept short.
const (
	maxQuestion = 120
	maxPrompt   = 600
	maxAnswer   = 900
	maxRubric   = 400
	maxCategory = 24
	maxName     = 24 // also the limit for an AI rater's model label
)

// MaxTaskBytes bounds the total text of one task.
const MaxTaskBytes = maxQuestion + maxPrompt + 2*maxAnswer + maxRubric + maxCategory

// initialOwner deploys the realm and posts tasks. Ownership can be moved
// with TransferOwnership.
const initialOwner address = "g1sndpl8jj05c33lpm82p63vm3hfkvyu38565l6p"

// Task formats: how a task is shown. The vote is still "ab" or "score".
const (
	FormatText  = "text"
	FormatChat  = "chat"  // prompt holds the conversation, one "user: ..." / "assistant: ..." turn per line
	FormatImage = "image" // images live off chain; the realm keeps each one's URL and sha256
)

// Limits for chat and image tasks, in bytes.
const (
	maxChatPrompt = 2000
	maxCaption    = 200
	maxURL        = 200
	maxReasoning  = 400
)

// media is an off-chain image and its sha256 (64 lowercase hex characters).
type media struct {
	url string
	sha string
}

// task is the stored text of a case.
type task struct {
	kind     string
	format   string
	category string
	question string
	prompt   string
	answerA  string
	answerB  string // empty for KindScore
	answerC  string // KindRank only
	answerD  string // KindRank only, optional (3 or 4 answers)
	rubric   string
	imgA     media
	imgB     media

	requester address // "" when the owner posted it directly
	approver  address // who approved it; "" for a direct owner post
	reasoning string  // the AI judge's note, set only after the count
	reasonBy  address
	panel     int  // first-panel size
	minutes   int  // the requester's estimate of minutes per juror (0 for owner-posted tasks)
	project   uint64 // 0 = none
	experts   bool // only holders of the category's expert badge are drawn
}

// rater is the realm-side profile of a juror. Stakes and totals live in
// the jury package; this holds the display data and category records.
type rater struct {
	name  string
	ai    bool
	model string       // AI raters only, e.g. "Claude Sonnet"; may be empty
	rank  string       // this rater's key in ranks
	areas []string     // domains this rater opted into; empty = every domain
	cats  []*catRecord // small: one entry per category the rater has sat in
}

// catRecord is a rater's settled results in one category.
type catRecord struct {
	category   string
	seats      int
	coherent   int
	incoherent int
	missed     int
	neutral    int
	abstained  int
	near       int
	won        int64
	lost       int64
	hist       uint16 // outcome of the last counted votes, newest in bit 0 (1 = agreed)
	histN      int    // how many of them are recorded, at most AutoRevokeWindow
}

var (
	// drawers maps an address allowed to draw to the hex sha256 its next draw
	// secret must hash to. There is no public draw: see Draw.
	drawers *avl.Tree
	owner   *ownable.Ownable
	court  *jury.Court
	tasks  *avl.Tree // caseKey(id) -> *task
	raters *avl.Tree // address -> *rater
	open   *avl.Tree // caseKey(id) -> true, for cases not yet final or cancelled
	ranks  *avl.Tree // rankKey -> address, one per rater, best first
)

const maxDrawers = 3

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
	ranks = avl.NewTree()
	drawers = avl.NewTree()
	initRequests()
	initDomains()
	initShadow()
	initLevels()
	initQuiz()
	initProjects()
	initAreas()
}

// Config returns the jury rules used by this realm: 3 jurors (7 and 15 on
// appeal), 1 GNOT minimum stake, 0.5 GNOT locked per seat, 20% of that
// lost for a wrong or missing vote, phases of about 2 hours (commit), 2
// hours (reveal) and 20 minutes (appeal window) at ~3.7-second blocks, at
// most 200 raters, stake changes that count in draws after about 10
// minutes, and abstaining (which this realm allows only to AI judges).
func Config() jury.Config {
	cfg := jury.DefaultConfig()
	cfg.CommitBlocks = 120 // DEMO: ~8 min
	cfg.RevealBlocks = 90 // DEMO: ~6 min
	cfg.AppealBlocks = 20 // DEMO: ~1 min
	cfg.DrawBlocks = 120 // DEMO: ~8 min
	cfg.MaxJurors = 200
	cfg.ActivationBlocks = 20 // DEMO: ~1 min
	cfg.AllowAbstain = true    // see Reveal: AI judges only
	return cfg
}

// ---------- raters ----------

// Register joins the rater pool. Send the stake (at least 1 GNOT) with the
// call. name is an optional display name (letters, digits, space, '_', '-',
// '.'; up to 24 bytes). entropy is the hex sha256 of a secret you keep; it
// is mixed into the randomness that draws juries. You can be drawn after
// about 10 minutes.
func Register(cur realm, name, entropy string) {
	caller := cur.Previous().Address()
	stake := receive(cur)
	if !validName(name) {
		panic("invalid name")
	}
	must(court.Join(caller, stake, entropy))
	raters.Set(caller.String(), &rater{name: name})
	setRank(caller)
	assertSolvent()
	chain.Emit("Register", "rater", caller.String(), "stake", itoa64(stake))
}

// AddStake adds the coins sent with the call to your stake. They count in
// draws after about 10 minutes.
func AddStake(cur realm) {
	caller := cur.Previous().Address()
	amount := receive(cur)
	must(court.AddStake(caller, amount))
	assertSolvent()
	chain.Emit("AddStake", "rater", caller.String(), "amount", itoa64(amount))
}

// RequestWithdraw announces that you will withdraw amount ugnot. About 10
// minutes later that stake stops counting in draws and Withdraw can send it
// to you. Until then it can still be drawn and locked.
func RequestWithdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.RequestWithdraw(caller, amount))
	chain.Emit("RequestWithdraw", "rater", caller.String(), "amount", itoa64(amount))
}

// CancelWithdraw drops your withdrawal request. If the stake had already
// stopped counting in draws, it counts again after about 10 minutes.
func CancelWithdraw(cur realm) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.CancelWithdraw(caller))
	chain.Emit("CancelWithdraw", "rater", caller.String())
}

// Withdraw sends amount ugnot of your free (not locked) stake back to you,
// at least about 10 minutes after RequestWithdraw covered it. What stays
// must be 0 or at least the minimum stake.
func Withdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	must(court.Withdraw(caller, amount))
	if _, ok := court.Juror(caller); !ok {
		ranks.Remove(getRater(caller).rank)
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

// NewTask posts a plain-text task and opens its case at once. Owner only.
// (Everyone else uses Post, which waits for approval.) Send the reward
// for the coherent jurors with the call (it may be 0). kind is "ab"
// (answerA vs answerB) or "score" (answerA alone, scored 1-5; answerB must
// be empty). Returns the case id.
func NewTask(cur realm, kind, category, question, prompt, answerA, answerB, rubricText string) uint64 {
	owner.AssertOwnedBy(cur.Previous().Address())
	reward := receive0(cur)
	t := &task{kind: kind, format: FormatText, category: category, question: question, prompt: prompt, answerA: answerA, answerB: answerB, rubric: rubricText}
	id := openCase(t, reward)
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
// the one that opened the case or appeal. It must be a direct wallet call.
//
// There is no public draw. Only an address registered with SetDrawer (the
// owner can register itself) can draw, and it must pass the next secret of
// its own hash chain: a value whose sha256 is DrawAnchor(caller). The secret
// becomes the new anchor, so each one works once and was fixed before the
// case existed. Nobody else can predict the jury; the cost is that a draw
// needs a drawer. A requester whose case is not drawn within ReclaimBlocks
// of approval can take back the reward and deposit (ReclaimUndrawn).
func Draw(cur realm, id uint64, secret string) {
	if !cur.Previous().IsUserCall() {
		panic("draw must be a direct wallet call")
	}
	noCoins(cur)
	if _, ok := court.Case(id); !ok {
		panic("unknown case")
	}
	caller := cur.Previous().Address()
	v := drawers.Get(caller.String())
	if v == nil {
		panic("only a registered drawer can draw")
	}
	if secret == "" || jury.SecretHash(secret) != v.(string) {
		panic("secret does not match the draw anchor")
	}
	t := getTask(id)
	ci, _ := court.Case(id)
	pool, restricted := drawPool(t, id, ci.Rounds >= 1)
	if restricted {
		if have, _ := court.EligibleCount(id, pool); have < mustSize(id) {
			noun := " raters"
			if t.experts {
				noun = " experts"
			}
			panic("waiting for " + strconv.Itoa(mustSize(id)-have) + " more " + t.category + noun)
		}
		must(court.DrawAmong(id, secret, pool))
	} else {
		must(court.DrawWithSecret(id, secret))
	}
	drawers.Set(caller.String(), secret)
	returnDeposit(cur, id)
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
// "score" tasks the vote is the score, 1 to 5. An AI judge may reveal 255
// (jury.VoteAbstain) to abstain, for example when asking in both answer
// orders gave different verdicts: the seat is not counted, rewarded or
// penalized.
func Reveal(cur realm, id uint64, vote int, salt string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	if vote == jury.VoteAbstain {
		if r := getRater(caller); r == nil || !r.ai {
			panic("only AI judges can abstain")
		}
	}
	must(court.Reveal(id, caller, vote, salt))
	chain.Emit("Reveal", "case", u64s(id), "rater", caller.String())
}

// Appeal asks for a bigger jury while the appeal window is open. Send
// exactly AppealFee(id) with the call. The fee joins the reward pot.
func Appeal(cur realm, id uint64) {
	caller := cur.Previous().Address()
	paid := receive0(cur)
	if t := getTask(id); t.experts {
		must(court.AppealAmong(id, caller, paid, expertsOf(t.category)))
	} else {
		must(court.Appeal(id, caller, paid))
	}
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
		setRank(p.Juror)
	}
	if set.Refund.Amount > 0 {
		send(cur, set.Refund.To, set.Refund.Amount)
	}
	finishReview(id, set.Ruling)
	assertSolvent()
	chain.Emit("Settle", "case", u64s(id), "ruling", strconv.Itoa(set.Ruling))
}

// ---------- owner ----------

// MarkAI labels a rater as an AI judge (or not), with an optional model name
// such as "Claude Sonnet" (same characters and length as a display name).
// The money rules are the same for everyone; only a rater labelled AI may
// abstain. Owner only.
func MarkAI(cur realm, rater address, isAI bool, model string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	r := getRater(rater)
	if r == nil {
		panic("not a registered rater")
	}
	if !validName(model) {
		panic("invalid model name")
	}
	if !isAI && model != "" {
		panic("only AI raters have a model name")
	}
	r.ai = isAI
	r.model = model
	chain.Emit("MarkAI", "rater", rater.String(), "ai", strconv.FormatBool(isAI), "model", model)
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

// SetDrawer registers an address that may draw, with the hex sha256 of the
// first secret it will use (the start of its own hash chain), or replaces
// that address's chain. At most 3 drawers. Owner only.
func SetDrawer(cur realm, addr address, newAnchor string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if b, err := hex.DecodeString(newAnchor); err != nil || len(b) != 32 || newAnchor != strings.ToLower(newAnchor) {
		panic("anchor must be 64 lowercase hex characters (a sha256)")
	}
	if !drawers.Has(addr.String()) && drawers.Size() >= maxDrawers {
		panic("at most " + strconv.Itoa(maxDrawers) + " drawers")
	}
	drawers.Set(addr.String(), newAnchor)
	chain.Emit("SetDrawer", "drawer", addr.String(), "anchor", newAnchor)
}

// RemoveDrawer takes an address off the drawer list. Owner only.
func RemoveDrawer(cur realm, addr address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if _, removed := drawers.Remove(addr.String()); !removed {
		panic("not a drawer")
	}
	chain.Emit("RemoveDrawer", "drawer", addr.String())
}

// TransferOwnership hands the owner role to a new address. Owner only.
func TransferOwnership(cur realm, newOwner address) {
	noCoins(cur)
	must(owner.TransferOwnership(0, cur, newOwner))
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
	return balance, court.Holdings() + pendingRewards + heldDeposits + feesHeld
}

// assertSolvent aborts the transaction if the realm holds less than it
// owes. It runs after every call that moves coins.
func assertSolvent() {
	bal, owed := Solvency()
	if bal < owed {
		panic("insolvent: holds " + itoa64(bal) + " but owes " + itoa64(owed))
	}
}

func realmAddress() address {
	return chain.PackageAddress("gno.land/r/nym-rubric001/rubricdemo/v1")
}

// ---------- helpers ----------

func (t *task) validate() int {
	if !validCategory(t.category) {
		panic("invalid category: use 1-24 of a-z, 0-9, '-'")
	}
	if len(t.question) == 0 || len(t.question) > maxQuestion {
		panic("question must be 1-" + strconv.Itoa(maxQuestion) + " bytes")
	}
	if len(t.rubric) == 0 || len(t.rubric) > maxRubric {
		panic("rubric must be 1-" + strconv.Itoa(maxRubric) + " bytes")
	}
	if t.kind != KindAB && t.kind != KindScore && t.kind != KindRank {
		panic("kind must be \"ab\", \"score\" or \"rank\"")
	}
	if t.kind != KindRank && (t.answerC != "" || t.answerD != "") {
		panic("only a rank task has more than two answers")
	}
	if t.kind == KindRank {
		return t.validateRank()
	}
	if t.kind == KindScore && t.answerB != "" {
		panic("a score task has no answerB")
	}
	promptMax := maxPrompt
	switch t.format {
	case FormatText:
		if t.imgA.url != "" || t.imgB.url != "" {
			panic("a text task has no images")
		}
	case FormatChat:
		promptMax = maxChatPrompt
		if t.imgA.url != "" || t.imgB.url != "" {
			panic("a chat task has no images")
		}
		if !strings.HasPrefix(t.prompt, "user:") {
			panic("a chat prompt starts with \"user:\" and has one \"user: ...\" or \"assistant: ...\" turn per line")
		}
	case FormatImage:
		t.imgA.check("imageA")
		if t.imgB.url != "" {
			// Two images for one prompt: A and B are the images, the answers are optional captions.
			if t.kind != KindAB {
				panic("two images need an A/B task")
			}
			t.imgB.check("imageB")
			if len(t.answerA) > maxCaption || len(t.answerB) > maxCaption {
				panic("captions are at most " + strconv.Itoa(maxCaption) + " bytes")
			}
			return 2
		}
		if t.imgB.sha != "" {
			panic("imageB needs a url")
		}
	default:
		panic("format must be \"text\", \"chat\" or \"image\"")
	}
	if len(t.prompt) == 0 || len(t.prompt) > promptMax {
		panic("prompt must be 1-" + strconv.Itoa(promptMax) + " bytes")
	}
	if len(t.answerA) == 0 || len(t.answerA) > maxAnswer {
		panic("answerA must be 1-" + strconv.Itoa(maxAnswer) + " bytes")
	}
	if t.kind == KindAB {
		if len(t.answerB) == 0 || len(t.answerB) > maxAnswer {
			panic("answerB must be 1-" + strconv.Itoa(maxAnswer) + " bytes")
		}
		return 2
	}
	return 5
}

// check panics unless m is an https URL and a 64-character lowercase hex sha256.
func (m media) check(label string) {
	if len(m.url) < 12 || len(m.url) > maxURL || !strings.HasPrefix(m.url, "https://") {
		panic(label + " url must be https and at most " + strconv.Itoa(maxURL) + " bytes")
	}
	for i := 0; i < len(m.url); i++ {
		if c := m.url[i]; c <= ' ' || c == '"' || c == '<' || c == '>' || c == '\\' || c == '`' || c == '(' || c == ')' || c >= 0x7f {
			panic(label + " url has a character that is not allowed")
		}
	}
	if len(m.sha) != 64 {
		panic(label + " sha256 must be 64 hex characters")
	}
	for i := 0; i < 64; i++ {
		if c := m.sha[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic(label + " sha256 must be lowercase hex")
		}
	}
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
	case jury.ResultAbstained:
		cr.abstained++
	case jury.ResultNear:
		cr.near++
	}
	switch p.Result {
	case jury.ResultCoherent, jury.ResultNear:
		cr.push(true)
	case jury.ResultIncoherent:
		cr.push(false)
	}
	checkAutoRevoke(p.Juror, category, cr)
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

// setRank moves a to its current place on the leaderboard.
func setRank(a address) {
	r := getRater(a)
	j, ok := court.Juror(a)
	if r == nil || !ok {
		return
	}
	key := rankKey(j)
	if key == r.rank {
		return
	}
	if r.rank != "" {
		ranks.Remove(r.rank)
	}
	r.rank = key
	ranks.Set(key, a)
}

// rankKey orders raters: those with a counted vote first, by agreement rate,
// then number of counted votes, then net stake change (all descending);
// the rest by address.
func rankKey(j jury.JurorInfo) string {
	s := j.Stats
	n := s.Coherent + s.Incoherent + s.Missed
	if n == 0 {
		return "1" + j.Address.String()
	}
	return "0" + pad(int64(100-Agreement(s)), 3) + pad(int64(1_000_000_000-n), 10) +
		pad((1<<62)-(s.Won-s.Lost), 19) + j.Address.String()
}

// pad writes a non-negative n with leading zeros to the given width.
func pad(n int64, width int) string {
	s := itoa64(n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func mustSize(id uint64) int {
	n, err := court.RoundSizeOf(id)
	must(err)
	return n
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
func u64s(n uint64) string  { return strconv.FormatUint(n, 10) }

// rankCount is the number of answers of a rank task: 3 or 4.
func (t *task) rankCount() int {
	if t.answerD != "" {
		return 4
	}
	return 3
}

// validateRank checks a rank task (text only, 3 or 4 answers) and returns
// its number of options: the number of orderings.
func (t *task) validateRank() int {
	if t.format != FormatText {
		panic("a rank task is text only")
	}
	if t.imgA.url != "" || t.imgB.url != "" {
		panic("a text task has no images")
	}
	if len(t.prompt) == 0 || len(t.prompt) > maxPrompt {
		panic("prompt must be 1-" + strconv.Itoa(maxPrompt) + " bytes")
	}
	for i, a := range []string{t.answerA, t.answerB, t.answerC} {
		if len(a) == 0 || len(a) > maxAnswer {
			panic("answer " + string(rune('A'+i)) + " must be 1-" + strconv.Itoa(maxAnswer) + " bytes")
		}
	}
	if len(t.answerD) > maxAnswer {
		panic("answer D must be at most " + strconv.Itoa(maxAnswer) + " bytes")
	}
	return jury.Factorial(t.rankCount())
}
