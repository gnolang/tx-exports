package rubrictest

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	jury "gno.land/p/nym-rubric001/jurytest/v3"
)

// Anyone can post a task. The reward and a refundable deposit are held by
// the realm until the owner or a moderator approves (a case opens, the
// reward goes into its escrow) or rejects (everything comes back). The
// deposit returns to the requester when the jury is drawn. If no draw
// happens within ReclaimBlocks of approval, the requester takes back the
// reward and the deposit.

const (
	MinReward     int64 = 1_000_000 // 1 GNOT
	Deposit       int64 = 500_000   // 0.5 GNOT, refunded
	SpamFee       int64 = 100_000   // 0.1 GNOT kept from the deposit when a task is rejected as spam
	ReclaimBlocks int64 = 70_054    // about 3 days at 3.7 s per block
	maxPending    int   = 200       // open requests the queue holds
	maxReports    int   = 50
)

// Request statuses.
const (
	StatusPending   = "pending"
	StatusApproved  = "approved"
	StatusRejected  = "rejected"
	StatusCancelled = "cancelled" // withdrawn by the requester before review
	StatusReclaimed = "reclaimed" // approved but never drawn; refunded after ReclaimBlocks
)

type request struct {
	id         uint64
	t          *task
	reward     int64
	deposit    int64 // still held; 0 once returned or refunded
	status     string
	postedAt   int64
	decidedAt  int64
	decidedBy  address
	hidden     bool
	reports    map[string]bool
	caseID     uint64
	spam       bool
}

var (
	requests       *avl.Tree // zero-padded request id -> *request
	byCase         *avl.Tree // caseKey -> request id (string)
	moderators     *avl.Tree // address -> true
	nextRequest    uint64
	pendingCount   int
	pendingRewards int64 // rewards of pending requests
	heldDeposits   int64 // deposits of pending and undrawn approved requests
	feesHeld       int64 // spam fees kept, owner can take them
)

func initRequests() {
	requests = avl.NewTree()
	byCase = avl.NewTree()
	moderators = avl.NewTree()
	nextRequest, pendingCount, pendingRewards, heldDeposits, feesHeld = 0, 0, 0, 0, 0
}

func reqKey(id uint64) string { return caseKey(id) }

func getRequest(id uint64) *request {
	v := requests.Get(reqKey(id))
	if v == nil {
		panic("unknown request")
	}
	return v.(*request)
}

func isModerator(a address) bool { return moderators.Has(a.String()) }

// assertStaff panics unless the caller is the owner or a moderator.
func assertStaff(a address) {
	if !owner.OwnedBy(a) && !isModerator(a) {
		panic("only the owner or a moderator can do this")
	}
}

// Post submits a task for review. Send at least MinReward + Deposit ugnot:
// Deposit is held and comes back when the jury is drawn, the rest is the
// reward for the coherent jurors. format is "text", "chat" or "image"
// (see the README). For image tasks give an https URL and the lowercase
// hex sha256 of the image file; the images stay off chain. imageB is only
// for two-image A/B tasks. Returns the request id.
func Post(cur realm, kind, format, category, question, prompt, answerA, answerB, rubricText, imgAURL, imgASha, imgBURL, imgBSha string, minutes int, projectID uint64) uint64 {
	caller := cur.Previous().Address()
	sent := receive(cur)
	if kind == KindRank {
		panic("use PostRank for a ranking task")
	}
	t := &task{
		kind: kind, format: format, category: category, question: question, prompt: prompt,
		answerA: answerA, answerB: answerB, rubric: rubricText,
		imgA: media{imgAURL, imgASha}, imgB: media{imgBURL, imgBSha},
	}
	return submit(caller, sent, t, minutes, projectID)
}

// PostRank submits a ranking task: jurors put 3 answers (leave answerD
// empty) or 4 answers in order, best first. Text only. See Post for the
// money, the estimate and the project; the ruling and payouts are described
// in the README and in the jury package (rank.gno).
func PostRank(cur realm, category, question, prompt, answerA, answerB, answerC, answerD, rubricText string, minutes int, projectID uint64) uint64 {
	caller := cur.Previous().Address()
	sent := receive(cur)
	t := &task{
		kind: KindRank, format: FormatText, category: category, question: question, prompt: prompt,
		answerA: answerA, answerB: answerB, answerC: answerC, answerD: answerD, rubric: rubricText,
	}
	return submit(caller, sent, t, minutes, projectID)
}

// submit is the shared part of Post and PostRank.
func submit(caller address, sent int64, t *task, minutes int, projectID uint64) uint64 {
	category := t.category
	if !isDomain(category) {
		panic("category must be one of the domains: " + strings.Join(Domains, ", "))
	}
	if !validMinutes(minutes) {
		panic("estimated minutes per juror must be 3, 5, 10, 20, 30 or 60")
	}
	if projectID != 0 {
		p := projects[projectID]
		if p == nil || p.owner != caller {
			panic("unknown project, or not yours")
		}
	}
	minReward := MinRewardFor(category, minutes)
	if sent < minReward+Deposit {
		panic("send at least " + itoa64(minReward+Deposit) + " ugnot: reward (min " + itoa64(minReward) + " for " + category + ") plus deposit " + itoa64(Deposit))
	}
	if pendingCount >= maxPending {
		panic("the review queue is full")
	}
	t.requester, t.minutes, t.project = caller, minutes, projectID
	t.validate()
	nextRequest++
	r := &request{id: nextRequest, t: t, reward: sent - Deposit, deposit: Deposit, status: StatusPending,
		postedAt: runtime.ChainHeight(), reports: map[string]bool{}}
	requests.Set(reqKey(r.id), r)
	pendingCount++
	pendingRewards += r.reward
	heldDeposits += r.deposit
	assertSolvent()
	chain.Emit("Post", "request", u64s(r.id), "requester", caller.String(), "reward", itoa64(r.reward))
	return r.id
}

// Approve opens a pending request as a case. Owner or moderator. The
// requester and the approver can never be drawn onto its jury.
func Approve(cur realm, id uint64) uint64 {
	caller := cur.Previous().Address()
	assertStaff(caller)
	noCoins(cur)
	r := getRequest(id)
	if r.status != StatusPending {
		panic("request is not pending")
	}
	caseID := openCase(r.t, r.reward, r.t.requester, caller)
	r.t.approver = caller
	r.status, r.decidedAt, r.decidedBy, r.caseID = StatusApproved, runtime.ChainHeight(), caller, caseID
	pendingCount--
	pendingRewards -= r.reward
	tasks.Set(caseKey(caseID), r.t)
	byCase.Set(caseKey(caseID), r.id)
	open.Set(caseKey(caseID), true)
	assertSolvent()
	chain.Emit("Approve", "request", u64s(id), "case", u64s(caseID), "by", caller.String())
	return caseID
}

// Reject refuses a pending request and refunds the requester: the reward
// and the deposit, minus SpamFee when spam is true. Owner or moderator.
func Reject(cur realm, id uint64, spam bool) {
	caller := cur.Previous().Address()
	assertStaff(caller)
	noCoins(cur)
	r := getRequest(id)
	if r.status != StatusPending {
		panic("request is not pending")
	}
	back := r.reward + r.deposit
	if spam {
		back -= SpamFee
		feesHeld += SpamFee
	}
	heldDeposits -= r.deposit
	pendingRewards -= r.reward
	pendingCount--
	r.deposit = 0
	r.status, r.decidedAt, r.decidedBy, r.spam = StatusRejected, runtime.ChainHeight(), caller, spam
	send(cur, r.t.requester, back)
	assertSolvent()
	chain.Emit("Reject", "request", u64s(id), "by", caller.String(), "spam", strconv.FormatBool(spam))
}

// CancelRequest lets a requester withdraw their own pending request and get
// everything back.
func CancelRequest(cur realm, id uint64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	r := getRequest(id)
	if r.status != StatusPending || r.t.requester != caller {
		panic("not your pending request")
	}
	back := r.reward + r.deposit
	heldDeposits -= r.deposit
	pendingRewards -= r.reward
	pendingCount--
	r.deposit = 0
	r.status, r.decidedAt = StatusCancelled, runtime.ChainHeight()
	send(cur, caller, back)
	assertSolvent()
	chain.Emit("CancelRequest", "request", u64s(id))
}

// Report flags a pending request (for example unsafe or personal content).
// Once per address and request.
func Report(cur realm, id uint64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	r := getRequest(id)
	if r.status != StatusPending {
		panic("only pending requests can be reported")
	}
	if r.reports[caller.String()] {
		panic("already reported")
	}
	if len(r.reports) >= maxReports {
		panic("enough reports")
	}
	r.reports[caller.String()] = true
	chain.Emit("Report", "request", u64s(id), "by", caller.String())
}

// Hide hides a reported pending request from the queue. Owner or moderator.
// It can still be approved or rejected later. Hide(false) shows it again.
func Hide(cur realm, id uint64, hide bool) {
	assertStaff(cur.Previous().Address())
	noCoins(cur)
	r := getRequest(id)
	if r.status != StatusPending {
		panic("request is not pending")
	}
	if hide && len(r.reports) == 0 {
		panic("only reported requests can be hidden")
	}
	r.hidden = hide
	chain.Emit("Hide", "request", u64s(id), "hidden", strconv.FormatBool(hide))
}

// ReclaimUndrawn gives the requester back the reward and any deposit still
// held when an approved task has not been drawn ReclaimBlocks after its
// approval. Requester only. The case is cancelled. It works once, and never
// after a draw.
func ReclaimUndrawn(cur realm, caseID uint64) {
	caller := cur.Previous().Address()
	noCoins(cur)
	v := byCase.Get(caseKey(caseID))
	if v == nil {
		panic("not a posted case")
	}
	r := getRequest(v.(uint64))
	if r.t.requester != caller {
		panic("only the requester can reclaim")
	}
	if r.status != StatusApproved {
		panic("nothing to reclaim")
	}
	if runtime.ChainHeight() < r.decidedAt+ReclaimBlocks {
		panic("too early: the jury can be drawn until block " + itoa64(r.decidedAt+ReclaimBlocks))
	}
	reward, err := court.Cancel(caseID)
	must(err) // fails once a jury was drawn
	back := reward + r.deposit
	heldDeposits -= r.deposit
	r.deposit = 0
	r.status = StatusReclaimed
	open.Remove(caseKey(caseID))
	send(cur, caller, back)
	assertSolvent()
	chain.Emit("ReclaimUndrawn", "case", u64s(caseID), "requester", caller.String())
}

// returnDeposit sends the deposit back to the requester once their case has
// its first jury. It does nothing for owner-posted cases.
func returnDeposit(cur realm, caseID uint64) {
	v := byCase.Get(caseKey(caseID))
	if v == nil {
		return
	}
	r := getRequest(v.(uint64))
	if r.deposit == 0 {
		return
	}
	d := r.deposit
	r.deposit = 0
	heldDeposits -= d
	send(cur, r.t.requester, d)
	assertSolvent()
}

// ---------- moderators ----------

// AddModerator lets an address approve, reject and hide pending requests.
// Nothing else: no funds, settings, drawers, fees or other moderators. Owner only.
func AddModerator(cur realm, who address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if !who.IsValid() {
		panic("invalid address")
	}
	moderators.Set(who.String(), true)
	chain.Emit("AddModerator", "moderator", who.String())
}

// RemoveModerator takes the role away at once. Owner only.
func RemoveModerator(cur realm, who address) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	if _, ok := moderators.Remove(who.String()); !ok {
		panic("not a moderator")
	}
	chain.Emit("RemoveModerator", "moderator", who.String())
}

// TakeFees sends the spam fees kept so far to the owner. Owner only.
func TakeFees(cur realm) {
	owner.AssertOwnedBy(cur.Previous().Address())
	noCoins(cur)
	n := feesHeld
	feesHeld = 0
	if n > 0 {
		send(cur, owner.Owner(), n)
	}
	assertSolvent()
}

// ---------- AI reasoning ----------

// SetReasoning stores an AI judge's short explanation of its vote. It is
// accepted only from a rater labelled AI and only after the votes of the
// case were counted, and is shown to the public from then on.
func SetReasoning(cur realm, id uint64, text string) {
	caller := cur.Previous().Address()
	noCoins(cur)
	rt := getRater(caller)
	if rt == nil || !rt.ai {
		panic("only an AI judge can add reasoning")
	}
	t := getTask(id)
	c, _ := court.Case(id)
	if c.Phase != jury.PhaseAppeal && c.Phase != jury.PhaseFinal {
		panic("reasoning is accepted after the count")
	}
	if t.reasoning != "" {
		panic("reasoning already set")
	}
	if len(text) == 0 || len(text) > maxReasoning {
		panic("reasoning must be 1-" + strconv.Itoa(maxReasoning) + " bytes")
	}
	t.reasoning, t.reasonBy = text, caller
	chain.Emit("SetReasoning", "case", u64s(id))
}

func revealedReasoning(t *task, c jury.CaseInfo) string {
	if c.Phase != jury.PhaseAppeal && c.Phase != jury.PhaseFinal {
		return ""
	}
	return t.reasoning
}

// ---------- reads ----------

// RequestInfo is a copy of a request.
type RequestInfo struct {
	ID        uint64
	Status    string
	Hidden    bool
	Reports   int
	Reward    int64
	Deposit   int64
	PostedAt  int64
	DecidedAt int64
	DecidedBy address // approver or rejecter
	Spam      bool
	CaseID    uint64
	Task      TaskInfo // Case is empty until approved; the AI reasoning is never shown here
}

// Request returns request id.
func Request(id uint64) (RequestInfo, bool) {
	v := requests.Get(reqKey(id))
	if v == nil {
		return RequestInfo{}, false
	}
	return requestInfo(v.(*request)), true
}

func requestInfo(r *request) RequestInfo {
	t := r.t
	ti := TaskInfo{Kind: t.kind, Format: t.format, Category: t.category, Question: t.question, Prompt: t.prompt,
		AnswerA: t.answerA, AnswerB: t.answerB, AnswerC: t.answerC, AnswerD: t.answerD, Rubric: t.rubric, ImageAURL: t.imgA.url, ImageASha: t.imgA.sha,
		ImageBURL: t.imgB.url, ImageBSha: t.imgB.sha, Requester: t.requester, Approver: t.approver}
	return RequestInfo{ID: r.id, Status: r.status, Hidden: r.hidden, Reports: len(r.reports), Reward: r.reward,
		Deposit: r.deposit, PostedAt: r.postedAt, DecidedAt: r.decidedAt, DecidedBy: r.decidedBy, Spam: r.spam,
		CaseID: r.caseID, Task: ti}
}

// RequestCount returns the number of requests ever posted (the highest id).
func RequestCount() uint64 { return nextRequest }

// Requests lists requests newest first. If status is not "", only that status.
func Requests(status string, offset, limit int) []RequestInfo {
	var out []RequestInfo
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	i := 0
	requests.ReverseIterate("", "", func(_ string, v any) bool {
		r := v.(*request)
		if status != "" && r.status != status {
			return false
		}
		if i >= offset {
			out = append(out, requestInfo(r))
		}
		i++
		return len(out) >= limit
	})
	return out
}

// RequestForCase returns the request id behind a posted case, or 0.
func RequestForCase(caseID uint64) uint64 {
	if v := byCase.Get(caseKey(caseID)); v != nil {
		return v.(uint64)
	}
	return 0
}

// Moderators lists the moderator addresses.
func Moderators() []address {
	var out []address
	moderators.Iterate("", "", func(k string, _ any) bool {
		out = append(out, address(k))
		return false
	})
	return out
}

// PendingRewards, HeldDeposits and FeesHeld are coins the realm holds for requests.
func PendingRewards() int64 { return pendingRewards }
func HeldDeposits() int64   { return heldDeposits }
func FeesHeld() int64       { return feesHeld }
