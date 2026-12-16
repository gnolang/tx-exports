package proofcircuit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

const (
	feeBPS          = 200
	absoluteCap     = 1000000000
	maxWindow       = 30 * 24 * 60 * 60
	grace           = 7 * 24 * 60 * 60
	pageSize        = 12
	challengeWindow = 24 * 60 * 60
	minPanelReveal  = 12 * 60 * 60
	maxInt64        = 9223372036854775807
)

// New local and testnet builds use a short commit phase. Public mainnet
// builds retain the original policy. Once deployed this duration is fixed.
const panelCommitTime = 12 * 60 * 60

// Deployment replaces this constant with the deploying namespace's address.
const bootstrapAdmin = "g1nq9yancgvdp3xqwwzchnl39hd9qluq87dj4qda"
const bootstrapPaused = true
const packagePath = "gno.land/r/g1nq9yancgvdp3xqwwzchnl39hd9qluq87dj4qda/proofcircuit"

var (
	admin                = address(bootstrapAdmin)
	verifier             = admin
	feeRecipient         = admin
	reviewers            = make(map[address]bool)
	quorumRegistry       = make(map[address]*verifierStats)
	capAmount      int64 = 50000000
	paused               = bootstrapPaused

	tasks                                                                                           = make(map[string]*task)
	projects                                                                                        = make(map[string]*project)
	wallets                                                                                         = make(map[address]*walletStats)
	order                                                                                           []string
	openCount, submittedCount, heldCount, proposedCount, disputedCount, settledCount, refundedCount int64
	locked, paid, refunded, fees                                                                    int64
)

type task struct {
	id, rubric, submission, hold, reasoning string
	poster, worker, rulingSigner            address
	bounty, deadline, decidedAt, confidence int64
	status, method                          string
	challenge                               bool
	challengeUntil                          int64
	proposedHash, disputeHash               string
	proposedSigner, challenger, autoHolder  address
	proposedApproved                        bool
	project                                 string
	sequence                                int
	panel                                   *reviewPanel
	workflow                                *bountyWorkflow
	quorum                                  *verificationQuorum
}

type verificationQuorum struct {
	members   []address
	threshold int
	ends      int64
	window    int64
	votes     map[address]*verifierVote
	verdict   string
}

type verifierVote struct {
	evidence   string
	approved   bool
	confidence int64
}

type verifierStats struct {
	active                               bool
	votes, approvals, decisive, lastVote int64
}

const quorumHoldReason = "The sealed verifier agreement was not reached. An independent reviewer must decide."

func SetQuorumVerifier(cur realm, account address, active bool) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	requireAccount(account, cur.Address())
	entry := quorumRegistry[account]
	if entry == nil {
		entry = &verifierStats{}
		quorumRegistry[account] = entry
	}
	entry.active = active
}

func quorumContains(q *verificationQuorum, account address) bool {
	if q != nil {
		for _, member := range q.members {
			if member == account {
				return true
			}
		}
	}
	return false
}

// SealWithQuorum snapshots eligible addresses and enforces a challenge window after agreement.
func SealWithQuorum(cur realm, id, rubric string, deadline, bounty int64, members string, threshold int, window int64) {
	runtime.AssertOriginCall()
	poster := cur.Previous().Address()
	if len(members) != 122 || (threshold != 2 && threshold != 3) || window < 6*3600 || window > 48*3600 {
		panic("quorum requires three distinct members and a threshold of two or three")
	}
	addresses := strings.Split(members, ",")
	if len(addresses) != 3 {
		panic("invalid quorum members")
	}
	q := &verificationQuorum{threshold: threshold, window: window, votes: make(map[address]*verifierVote)}
	for _, raw := range addresses {
		account := address(raw)
		entry := quorumRegistry[account]
		if !account.IsValid() || account == poster || account == admin || account == verifier ||
			account == feeRecipient || entry == nil || !entry.active || quorumContains(q, account) {
			panic("invalid or interested quorum member")
		}
		q.members = append(q.members, account)
	}
	seal(cur, id, rubric, deadline, bounty, true)
	tasks[id].quorum = q
}

func quorumCounts(q *verificationQuorum) (int, int) {
	yes, no := 0, 0
	for _, member := range q.members {
		if vote := q.votes[member]; vote != nil {
			if vote.approved {
				yes++
			} else {
				no++
			}
		}
	}
	return yes, no
}

func quorumVotes(q *verificationQuorum) string {
	votes := make([]string, 0, 3)
	for _, member := range q.members {
		if vote := q.votes[member]; vote != nil {
			votes = append(votes, `{"approved":`+strconv.FormatBool(vote.approved)+
				`,"confidence":`+number(vote.confidence)+`,"evidence":`+quote(vote.evidence)+
				`,"verifier":`+quote(string(member))+"}")
		}
	}
	return "[" + strings.Join(votes, ",") + "]"
}

func quorumTranscript(t *task, approved bool) string {
	q := t.quorum
	return `{"approved":` + strconv.FormatBool(approved) + `,"id":` + quote(t.id) +
		`,"policy":"rubric-quorum-v1","realm":` + quote(packagePath) + `,"rubric":` + quote(t.rubric) +
		`,"submission":` + quote(t.submission) + `,"threshold":` + strconv.Itoa(q.threshold) +
		`,"votes":` + quorumVotes(q) + "}"
}

func CastVerifierVote(cur realm, id, submission, evidence string, approved bool, confidence int64) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	q := t.quorum
	now := time.Now().Unix()
	if t.status != "SUBMITTED" || !quorumContains(q, caller) || now >= q.ends ||
		q.votes[caller] != nil || t.submission != submission || !validHex(evidence, 64) ||
		confidence < 70 || confidence > 100 {
		panic("verifier vote rejected")
	}
	q.votes[caller] = &verifierVote{evidence: evidence, approved: approved, confidence: confidence}
	profile := quorumRegistry[caller]
	profile.votes++
	profile.lastVote = now
	if approved {
		profile.approvals++
	}
	chain.Emit("CastVerifierVote", "id", id, "reasoning", evidence, "signer", string(caller))
	yes, no := quorumCounts(q)
	if yes < q.threshold && no < q.threshold {
		return
	}
	var minimum int64 = 100
	for _, vote := range q.votes {
		if vote.approved == approved && vote.confidence < minimum {
			minimum = vote.confidence
		}
	}
	profile.decisive++
	wallet(caller).evaluated++
	q.verdict = quorumTranscript(t, approved)
	digest := sha256.Sum256([]byte(q.verdict))
	t.proposedHash, t.proposedSigner, t.proposedApproved = hex.EncodeToString(digest[:]), caller, approved
	t.challengeUntil, t.confidence, t.status = now+q.window, minimum, "PROPOSED"
	submittedCount--
	proposedCount++
	chain.Emit("ProposeVerdict", "id", id, "reasoning", t.proposedHash, "signer", string(caller))
}

func canReferQuorum(t *task, now int64) bool {
	if t.status != "SUBMITTED" || t.quorum == nil || now >= t.deadline+grace {
		return false
	}
	q := t.quorum
	yes, no := quorumCounts(q)
	unused := len(q.members) - yes - no
	return now >= q.ends || (yes+unused < q.threshold && no+unused < q.threshold)
}

func ReferVerifierQuorum(cur realm, id string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if !canReferQuorum(t, time.Now().Unix()) {
		panic("quorum can still decide")
	}
	digest := sha256.Sum256([]byte(`{"hold":` + quote(quorumHoldReason) + `,"v":1}`))
	t.hold, t.status = hex.EncodeToString(digest[:]), "HELD"
	submittedCount--
	heldCount++
	chain.Emit("RecordHold", "id", id, "reason", t.hold, "signer", string(caller))
}

func QueryVerifierQuorum(id string) string {
	t := tasks[id]
	if t == nil || t.quorum == nil {
		return "null"
	}
	q := t.quorum
	members := make([]string, 0, 3)
	for _, member := range q.members {
		members = append(members, quote(string(member)))
	}
	return `{"members":[` + strings.Join(members, ",") + `],"threshold":` + strconv.Itoa(q.threshold) +
		`,"voteUntil":` + number(q.ends) + `,"votes":` + quorumVotes(q) +
		`,"challengeSeconds":` + number(q.window) +
		`,"referable":` + strconv.FormatBool(canReferQuorum(t, time.Now().Unix())) + "}"
}

func QueryQuorumVerifier(account address) string {
	entry := quorumRegistry[account]
	if entry == nil {
		return "null"
	}
	return `{"active":` + strconv.FormatBool(entry.active) + `,"votes":` + number(entry.votes) + `,"approvals":` + number(entry.approvals) +
		`,"decisive":` + number(entry.decisive) + `,"lastVote":` + number(entry.lastVote) + "}"
}

type bountyWorkflow struct {
	mode, revisionReasons string
	apps                  []workerApplication
	selected              address
	reservedUntil         int64
	accepted              bool
	maxRevisions          int
	revisionUntil         int64
	revisions             []revisionEntry
	splits                []paymentShare
	teamAccepted          map[address]bool
}

type workerApplication struct {
	account          address
	proposal, status string
}

type revisionEntry struct {
	before, after, reason, detail string
	reviewer                      address
}

type paymentShare struct {
	account address
	amount  int64
}

type reviewPanel struct {
	members     []address
	quorum      int
	commitUntil int64
	votes       map[address]*reviewVote
	decision    string
}

type reviewVote struct {
	commit, evidence string
	approved         bool
}

type project struct {
	ids        []string
	sequential bool
	total      int64
}

type walletStats struct {
	posted, worked, approved, rejected, refunds, disputed, evaluated, reviewed, overturned int64
	fundedAndSettled, disputesWon, evaluationsReviewed                                     int64
	earned, spent                                                                          int64
}

func SetOperators(cur realm, nextVerifier, nextFee address) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	requireAccount(nextVerifier, cur.Address())
	requireAccount(nextFee, cur.Address())
	verifier, feeRecipient = nextVerifier, nextFee
}

func SetReviewer(cur realm, account address, enabled bool) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	requireAccount(account, cur.Address())
	reviewers[account] = enabled
}

func SetLimits(cur realm, amount int64, pauseNewTasks bool) {
	runtime.AssertOriginCall()
	onlyAdmin(cur)
	if amount < 1 || amount > absoluteCap {
		panic("invalid bounty cap")
	}
	capAmount, paused = amount, pauseNewTasks
}

func Seal(cur realm, id, rubric string, deadline, bounty int64) {
	runtime.AssertOriginCall()
	seal(cur, id, rubric, deadline, bounty, false)
}

func SealWithChallenge(cur realm, id, rubric string, deadline, bounty int64) {
	runtime.AssertOriginCall()
	seal(cur, id, rubric, deadline, bounty, true)
}

// SealWithPanel fixes an allowlisted reviewer panel before accepting escrow.
// The panel resolves contested automated decisions. A normal hold still uses independent review.
func SealWithPanel(cur realm, id, rubric string, deadline, bounty int64, members string, quorum int) {
	runtime.AssertOriginCall()
	poster := cur.Previous().Address()
	if len(members) > 210 {
		panic("invalid reviewer panel")
	}
	parts := strings.Split(members, ",")
	if len(parts) < 3 || len(parts) > 5 || quorum <= len(parts)/2 || quorum > len(parts) {
		panic("panel requires a majority quorum of three to five reviewers")
	}
	panel := &reviewPanel{quorum: quorum, votes: make(map[address]*reviewVote)}
	for _, member := range parts {
		account := address(member)
		if !account.IsValid() || !reviewers[account] || account == poster || account == verifier ||
			account == feeRecipient || inPanel(panel, account) {
			panic("invalid or interested reviewer")
		}
		panel.members = append(panel.members, account)
	}
	seal(cur, id, rubric, deadline, bounty, true)
	tasks[id].panel = panel
}

func inPanel(panel *reviewPanel, account address) bool {
	if panel != nil {
		for _, member := range panel.members {
			if member == account {
				return true
			}
		}
	}
	return false
}

// Supported on the versioned candidate. The existing Seal methods retain their original policies.
func GetWorkflowVersion() string {
	return "rubric-workflow-v1"
}

// SealWorkflow commits assignment controls, an optional independent revision policy, and fixed payouts.
// Shares use address:ugnot rows. The first contributor is the designated submitter.
func SealWorkflow(cur realm, id, rubric string, deadline, bounty int64, mode string, maxRevisions int, revisionUntil int64, reasons, shares string) {
	runtime.AssertOriginCall()
	poster := cur.Previous().Address()
	validateNewTask(id, rubric, deadline, bounty)
	if mode != "open" && mode != "selection" && mode != "invitation" && mode != "team" {
		panic("invalid participation mode")
	}
	if maxRevisions < 0 || maxRevisions > 3 {
		panic("revision limit out of range")
	}
	if maxRevisions == 0 {
		if revisionUntil != 0 || reasons != "" {
			panic("revision policy must be disabled")
		}
	} else {
		if revisionUntil <= deadline || revisionUntil > deadline+grace-86400 ||
			(reasons != "requirements" && reasons != "evidence" && reasons != "both") {
			panic("invalid revision policy")
		}
	}
	workflow := &bountyWorkflow{mode: mode, maxRevisions: maxRevisions, revisionUntil: revisionUntil, revisionReasons: reasons}
	if len(shares) > 260 || (mode == "team") != (shares != "") {
		panic("team requires a sealed allocation")
	}
	if mode == "team" {
		workflow.teamAccepted = make(map[address]bool)
		parts := strings.Split(shares, ",")
		if len(parts) < 2 || len(parts) > 5 {
			panic("team must have two to five contributors")
		}
		var total int64
		for _, detail := range parts {
			fields := strings.Split(detail, ":")
			if len(fields) != 2 {
				panic("invalid payment allocation")
			}
			account := address(fields[0])
			requireAccount(account, cur.Address())
			value, err := strconv.ParseInt(fields[1], 10, 64)
			if err != nil || value < 1 || value > absoluteCap || account == poster || account == verifier ||
				account == feeRecipient || onTeam(workflow, account) {
				panic("invalid payment recipient or amount")
			}
			total += value
			workflow.splits = append(workflow.splits, paymentShare{account: account, amount: value})
		}
		if total != bounty-protocolFee(bounty) {
			panic("shares must equal the exact net payout")
		}
	}
	requireFunding(cur, bounty)
	openTask(poster, id, rubric, deadline, bounty, false)
	tasks[id].workflow = workflow
	chain.Emit("SealWorkflow", "id", id, "mode", mode)
}

func onTeam(w *bountyWorkflow, account address) bool {
	if w != nil {
		for _, part := range w.splits {
			if part.account == account {
				return true
			}
		}
	}
	return false
}

func applicationIndex(w *bountyWorkflow, account address) int {
	for index, app := range w.apps {
		if app.account == account {
			return index
		}
	}
	return -1
}

func teamReady(w *bountyWorkflow) bool {
	for _, part := range w.splits {
		if !w.teamAccepted[part.account] {
			return false
		}
	}
	return len(w.splits) > 0
}

func SetTeamAcceptance(cur realm, id string, accept bool) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	w := t.workflow
	if t.status != "OPEN" || time.Now().Unix() >= t.deadline || !onTeam(w, caller) || w.teamAccepted[caller] == accept {
		panic("team consent is unavailable")
	}
	w.teamAccepted[caller] = accept
	chain.Emit("SetTeamAcceptance", "id", id, "wallet", string(caller), "accepted", strconv.FormatBool(accept))
}

func openAssignment(t *task, now int64) *bountyWorkflow {
	w := t.workflow
	if t.status != "OPEN" || now >= t.deadline || w == nil || (w.mode != "selection" && w.mode != "invitation") {
		panic("assignment is closed")
	}
	return w
}

func ApplyForBounty(cur realm, id, proposal string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	w := openAssignment(t, time.Now().Unix())
	if w.mode != "selection" || caller == t.poster || caller == verifier || !validHex(proposal, 64) ||
		applicationIndex(w, caller) >= 0 || len(w.apps) >= 20 {
		panic("cannot apply")
	}
	w.apps = append(w.apps, workerApplication{account: caller, proposal: proposal, status: "pending"})
	chain.Emit("ApplyForBounty", "id", id, "proposal", proposal, "signer", string(caller))
}

func CloseApplication(cur realm, id string, applicant address) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	w := openAssignment(t, now)
	index := applicationIndex(w, applicant)
	if index < 0 || w.apps[index].status != "pending" || (w.selected == applicant && now < w.reservedUntil) ||
		(caller != t.poster && caller != applicant) {
		panic("cannot close application")
	}
	status := "rejected"
	if caller == applicant {
		status = "withdrawn"
	}
	w.apps[index].status = status
	chain.Emit("CloseApplication", "id", id, "applicant", string(applicant), "status", status)
}

func AssignWorker(cur realm, id string, recipient address, until int64) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	w := openAssignment(t, now)
	requireAccount(recipient, cur.Address())
	if caller != t.poster || recipient == t.poster || recipient == verifier || until <= now || until > t.deadline ||
		(w.selected != "" && now < w.reservedUntil) {
		panic("cannot reserve worker")
	}
	if w.mode == "selection" {
		index := applicationIndex(w, recipient)
		if index < 0 || w.apps[index].status != "pending" {
			panic("an eligible application is required")
		}
	}
	w.selected, w.reservedUntil, w.accepted = recipient, until, false
	chain.Emit("AssignWorker", "id", id, "worker", string(recipient), "until", number(until))
}

func AcceptAssignment(cur realm, id string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	w := openAssignment(t, now)
	if caller != w.selected || now >= w.reservedUntil || w.accepted {
		panic("assignment not available")
	}
	w.accepted = true
	chain.Emit("AcceptAssignment", "id", id, "worker", string(caller))
}

func ReleaseAssignment(cur realm, id string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	w := openAssignment(t, now)
	if w.selected == "" || (caller != w.selected && (caller != t.poster || w.accepted && now < w.reservedUntil)) {
		panic("accepted reservations are protected until expiry")
	}
	chain.Emit("ReleaseAssignment", "id", id, "worker", string(w.selected))
	w.selected, w.reservedUntil, w.accepted = "", 0, false
}

func canSubmitForWorkflow(w *bountyWorkflow, caller address, now int64) bool {
	if w == nil || w.mode == "open" {
		return true
	}
	if w.mode == "team" {
		return w.splits[0].account == caller && teamReady(w)
	}
	return w.accepted && w.selected == caller && now < w.reservedUntil
}

func revisionPending(w *bountyWorkflow) bool {
	return w != nil && len(w.revisions) > 0 && w.revisions[len(w.revisions)-1].after == ""
}

func RequestRevision(cur realm, id, submission, reason, detail string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	w := t.workflow
	if w == nil || t.status != "HELD" || !independentReviewer(caller, t) ||
		t.submission != submission || revisionPending(w) || len(w.revisions) >= w.maxRevisions ||
		time.Now().Unix() >= w.revisionUntil || !validHex(detail, 64) ||
		(reason != "requirements" && reason != "evidence") || (w.revisionReasons != "both" && w.revisionReasons != reason) {
		panic("cannot request revision")
	}
	w.revisions = append(w.revisions, revisionEntry{before: submission, reason: reason, detail: detail, reviewer: caller})
	chain.Emit("RequestRevision", "id", id, "submission", submission, "reason", detail, "signer", string(caller))
}

func SubmitRevision(cur realm, id, submission string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	w := t.workflow
	if t.status != "HELD" || !revisionPending(w) || caller != t.worker ||
		time.Now().Unix() >= w.revisionUntil || !validHex(submission, 64) || submission == t.submission {
		panic("cannot submit revision")
	}
	for _, entry := range w.revisions {
		if entry.before == submission {
			panic("a previous submission cannot be reused")
		}
	}
	w.revisions[len(w.revisions)-1].after = submission
	t.submission, t.hold = submission, ""
	chain.Emit("SubmitRevision", "id", id, "submission", submission, "signer", string(caller))
	chain.Emit("SubmitWork", "id", id, "submission", submission)
}

func seal(cur realm, id, rubric string, deadline, bounty int64, challenge bool) {
	validateNewTask(id, rubric, deadline, bounty)
	requireFunding(cur, bounty)
	openTask(cur.Previous().Address(), id, rubric, deadline, bounty, challenge)
}

func validateNewTask(id, rubric string, deadline, bounty int64) {
	now := time.Now().Unix()
	if paused || !validHex(id, 32) || !validHex(rubric, 64) || tasks[id] != nil {
		panic("cannot seal task")
	}
	if deadline <= now || deadline > now+maxWindow {
		panic("deadline must be within the next 30 days")
	}
	if bounty < 1 || bounty > capAmount {
		panic("invalid bounty amount")
	}
}

func requireFunding(cur realm, bounty int64) {
	sent := unsafe.OriginSend()
	if !cur.Previous().IsUserCall() || len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != bounty {
		panic("attach the exact bounty in ugnot")
	}
	// Reserve enough counter capacity for either terminal outcome before taking funds.
	if maxInt64-paid-fees-refunded-locked < bounty {
		panic("escrow accounting limit")
	}
}

func openTask(poster address, id, rubric string, deadline, bounty int64, challenge bool) {
	tasks[id] = &task{id: id, rubric: rubric, poster: poster, bounty: bounty, deadline: deadline, status: "OPEN", challenge: challenge}
	wallet(poster).posted++
	order = append(order, id)
	locked += bounty
	openCount++
	chain.Emit("Seal", "id", id, "rubric", rubric)
}

// SealProject accepts two to six id:rubric:deadline:ugnot rows separated by commas.
// Every milestone has its own commitment, challenge and terminal payment.
func SealProject(cur realm, id, plan string, sequential, challenge bool) {
	runtime.AssertOriginCall()
	poster := cur.Previous().Address()
	if !validHex(id, 32) || projects[id] != nil || len(plan) > 800 {
		panic("invalid or duplicate project")
	}
	rows := strings.Split(plan, ",")
	if len(rows) < 2 || len(rows) > 6 {
		panic("project requires two to six milestones")
	}
	var terms []task
	var ids []string
	total := int64(0)
	var lastDeadline int64
	for _, row := range rows {
		fields := strings.Split(row, ":")
		if len(fields) != 4 {
			panic("invalid milestone row")
		}
		for _, prior := range ids {
			if prior == fields[0] {
				panic("duplicate milestone")
			}
		}
		deadline, deadlineErr := strconv.ParseInt(fields[2], 10, 64)
		reward, rewardErr := strconv.ParseInt(fields[3], 10, 64)
		if deadlineErr != nil || rewardErr != nil || (sequential && deadline <= lastDeadline) {
			panic("invalid milestone amount or deadline")
		}
		validateNewTask(fields[0], fields[1], deadline, reward)
		total += reward
		lastDeadline = deadline
		ids = append(ids, fields[0])
		terms = append(terms, task{id: fields[0], rubric: fields[1], deadline: deadline, bounty: reward})
	}
	if total > capAmount {
		panic("project exceeds bounty cap")
	}
	requireFunding(cur, total)
	projects[id] = &project{ids: ids, sequential: sequential, total: total}
	for index, term := range terms {
		openTask(poster, term.id, term.rubric, term.deadline, term.bounty, challenge)
		tasks[term.id].project = id
		tasks[term.id].sequence = index
	}
	chain.Emit("SealProject", "id", id, "total", number(total))
}

func milestoneOpen(t *task) bool {
	if t.project == "" || t.sequence == 0 {
		return true
	}
	p := projects[t.project]
	return !p.sequential || tasks[p.ids[t.sequence-1]].status == "SETTLED"
}

func SubmitWork(cur realm, id, submission string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if t.status != "OPEN" || t.poster == caller || time.Now().Unix() >= t.deadline ||
		!validHex(submission, 64) || !milestoneOpen(t) || inPanel(t.panel, caller) ||
		quorumContains(t.quorum, caller) ||
		!canSubmitForWorkflow(t.workflow, caller, time.Now().Unix()) {
		panic("cannot submit work")
	}
	t.worker, t.submission, t.status = caller, submission, "SUBMITTED"
	if t.quorum != nil {
		t.quorum.ends = time.Now().Unix() + challengeWindow
	}
	wallet(caller).worked++
	openCount--
	submittedCount++
	chain.Emit("SubmitWork", "id", id, "submission", submission)
}

func RecordHold(cur realm, id, submission, reason string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if t.quorum != nil || !independentHolder(caller, t) || t.status != "SUBMITTED" ||
		t.submission != submission || !validHex(reason, 64) || time.Now().Unix() >= t.deadline+grace {
		panic("cannot place a hold")
	}
	t.hold, t.status = reason, "HELD"
	if caller == verifier {
		t.autoHolder = caller
	}
	submittedCount--
	heldCount++
	chain.Emit("RecordHold", "id", id, "reason", reason, "signer", string(caller))
}

func fitsChallengeWindow(t *task, now int64) bool {
	window := int64(challengeWindow)
	if t.panel != nil {
		// Even a last-second challenge must leave the full reveal opportunity.
		window += panelCommitTime + minPanelReveal
	}
	return now+window < t.deadline+grace
}

func RecordVerdict(cur realm, id, submission, reasoning string, approved bool, confidence int64) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	revisionReview := t.workflow != nil && t.workflow.maxRevisions > 0
	ai := t.quorum == nil && t.status == "SUBMITTED" && !revisionReview && caller == verifier && caller != t.poster && caller != t.worker &&
		!onTeam(t.workflow, caller)
	human := t.status == "HELD" && (!revisionPending(t.workflow) || !approved && time.Now().Unix() >= t.workflow.revisionUntil) &&
		independentReviewer(caller, t) && confidence == 100
	dispute := t.status == "DISPUTED" && t.panel == nil && independentReviewer(caller, t) && confidence == 100
	if (!ai && !human && !dispute) || t.submission != submission || !validHex(reasoning, 64) ||
		confidence < 70 || confidence > 100 || time.Now().Unix() >= t.deadline+grace {
		panic("cannot record verdict")
	}
	if ai && t.challenge {
		if !fitsChallengeWindow(t, time.Now().Unix()) {
			panic("automatic verdict requires confidence and a full challenge window")
		}
		t.proposedHash, t.proposedSigner, t.proposedApproved = reasoning, caller, approved
		t.challengeUntil, t.confidence = time.Now().Unix()+challengeWindow, confidence
		t.status = "PROPOSED"
		submittedCount--
		proposedCount++
		wallet(caller).evaluated++
		chain.Emit("ProposeVerdict", "id", id, "reasoning", reasoning, "signer", string(caller))
		return
	}
	if dispute {
		recordDisputeOutcome(t, approved)
		t.method = "human"
		wallet(caller).reviewed++
	} else if human {
		heldCount--
		t.method = "human"
		wallet(caller).reviewed++
	} else {
		submittedCount--
		t.method = "ai"
		wallet(caller).evaluated++
	}
	settle(cur, t, caller, reasoning, approved, confidence)
}

func recordDisputeOutcome(t *task, approved bool) {
	disputedCount--
	wallet(t.proposedSigner).evaluationsReviewed++
	if approved != t.proposedApproved {
		wallet(t.proposedSigner).overturned++
		wallet(t.challenger).disputesWon++
	}
}

func OpenDispute(cur realm, id, proposal, reason string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if !canChallenge(t, caller, proposal, time.Now().Unix()) || !validHex(reason, 64) {
		panic("cannot challenge verdict")
	}
	t.status, t.disputeHash, t.challenger = "DISPUTED", reason, caller
	if t.panel != nil {
		t.panel.commitUntil = time.Now().Unix() + panelCommitTime
	}
	proposedCount--
	disputedCount++
	wallet(caller).disputed++
	chain.Emit("OpenDispute", "id", id, "reason", reason, "signer", string(caller))
}

func canReviewPanel(t *task, member address, now int64) bool {
	return t.status == "DISPUTED" && now < t.deadline+grace &&
		inPanel(t.panel, member) && independentReviewer(member, t)
}

func canCommitPanel(t *task, member address, now int64) bool {
	return canReviewPanel(t, member, now) && now < t.panel.commitUntil && t.panel.votes[member] == nil
}

func canRevealPanel(t *task, member address, now int64) bool {
	return canReviewPanel(t, member, now) && now >= t.panel.commitUntil
}

func panelVoteDigest(t *task, reviewer address, approved bool, evidence, nonce string) string {
	bound := strings.Join([]string{"rubric-panel-v1", packagePath, t.id, t.proposedHash, t.disputeHash,
		string(reviewer), strconv.FormatBool(approved), evidence, nonce}, "|")
	digest := sha256.Sum256([]byte(bound))
	return hex.EncodeToString(digest[:])
}

func CommitPanelVote(cur realm, id, commitment string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	if !canCommitPanel(t, caller, now) || !validHex(commitment, 64) {
		panic("invalid panel vote commitment")
	}
	t.panel.votes[caller] = &reviewVote{commit: commitment}
	chain.Emit("CommitPanelVote", "id", id, "signer", string(caller), "commitment", commitment)
}

func RevealPanelVote(cur realm, id string, approve bool, evidence, nonce string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	now := time.Now().Unix()
	if !canRevealPanel(t, caller, now) || !validHex(evidence, 64) || !validHex(nonce, 32) {
		panic("invalid panel reveal phase")
	}
	vote := t.panel.votes[caller]
	if vote == nil || vote.evidence != "" || vote.commit != panelVoteDigest(t, caller, approve, evidence, nonce) {
		panic("vote does not match the commitment")
	}
	vote.approved, vote.evidence = approve, evidence
	wallet(caller).reviewed++
	chain.Emit("RevealPanelVote", "id", id, "signer", string(caller), "evidence", evidence)
	support := 0
	for _, member := range t.panel.members {
		other := t.panel.votes[member]
		if other != nil && other.evidence != "" && other.approved == approve && independentReviewer(member, t) {
			support++
		}
	}
	if support >= t.panel.quorum {
		t.panel.decision = panelDecision(t, approve)
		digest := sha256.Sum256([]byte(t.panel.decision))
		recordDisputeOutcome(t, approve)
		t.method = "panel"
		settle(cur, t, caller, hex.EncodeToString(digest[:]), approve, 100)
	}
}

func panelDecision(t *task, approved bool) string {
	var votes []string
	for _, member := range t.panel.members {
		vote := t.panel.votes[member]
		if vote != nil && vote.evidence != "" && independentReviewer(member, t) {
			votes = append(votes, "{\"approved\":"+strconv.FormatBool(vote.approved)+
				",\"evidence\":"+quote(vote.evidence)+",\"reviewer\":"+quote(string(member))+"}")
		}
	}
	// Field order matches stableStringify in the public proof verifier.
	return "{\"approved\":" + strconv.FormatBool(approved) + ",\"dispute\":" + quote(t.disputeHash) +
		",\"policy\":\"rubric-panel-v1\",\"proposal\":" + quote(t.proposedHash) + ",\"quorum\":" + strconv.Itoa(t.panel.quorum) +
		",\"votes\":[" + strings.Join(votes, ",") + "]}"
}

func QueryDisputeStatus(id string) string {
	t := tasks[id]
	if t == nil || t.panel == nil {
		return "null"
	}
	var members []string
	for _, member := range t.panel.members {
		vote := t.panel.votes[member]
		members = append(members, "{\"wallet\":"+quote(string(member))+
			",\"committed\":"+strconv.FormatBool(vote != nil)+
			",\"revealed\":"+strconv.FormatBool(vote != nil && vote.evidence != "")+"}")
	}
	return "{\"status\":" + quote(t.status) + ",\"quorum\":" + strconv.Itoa(t.panel.quorum) +
		",\"commitSeconds\":" + number(panelCommitTime) +
		",\"commitUntil\":" + number(t.panel.commitUntil) + ",\"revealUntil\":" + number(t.deadline+grace) +
		",\"members\":[" + strings.Join(members, ",") + "]}"
}

func canChallenge(t *task, caller address, proposal string, now int64) bool {
	return t.status == "PROPOSED" && now < t.challengeUntil && t.proposedHash == proposal &&
		(t.proposedApproved && caller == t.poster || !t.proposedApproved && caller == t.worker)
}

func canFinalize(t *task, proposal string, now int64) bool {
	return t.status == "PROPOSED" && t.proposedHash == proposal && now >= t.challengeUntil
}

func FinalizeVerdict(cur realm, id, proposal string) {
	runtime.AssertOriginCall()
	actor(cur)
	t := lookup(id)
	if !canFinalize(t, proposal, time.Now().Unix()) {
		panic("verdict is not ready to finalize")
	}
	proposedCount--
	t.method = "ai"
	if t.quorum != nil {
		t.method = "quorum"
	}
	settle(cur, t, t.proposedSigner, t.proposedHash, t.proposedApproved, t.confidence)
}

func settle(cur realm, t *task, caller address, reasoning string, approved bool, confidence int64) {
	t.reasoning, t.rulingSigner, t.confidence, t.decidedAt = reasoning, caller, confidence, time.Now().Unix()
	t.status = "REFUNDED"
	locked -= t.bounty
	if approved {
		t.status = "SETTLED"
		fee := protocolFee(t.bounty)
		payout := t.bounty - fee
		poster := wallet(t.poster)
		if paid > maxInt64-payout || fees > maxInt64-fee || poster.spent > maxInt64-t.bounty {
			panic("payout accounting limit")
		}
		paid += payout
		fees += fee
		settledCount++
		poster.spent += t.bounty
		poster.fundedAndSettled++
		if t.workflow != nil && len(t.workflow.splits) > 0 {
			for _, part := range t.workflow.splits {
				payWorker(cur, part.account, part.amount)
			}
		} else {
			payWorker(cur, t.worker, payout)
		}
		send(cur, feeRecipient, fee)
	} else {
		wallet(t.worker).rejected++
		refund(cur, t)
	}
	chain.Emit("RecordVerdict", "id", t.id, "reasoning", reasoning, "outcome", t.status)
}

func payWorker(cur realm, account address, amount int64) {
	stats := wallet(account)
	stats.approved++
	stats.earned += amount
	send(cur, account, amount)
}

func CancelBounty(cur realm, id string) {
	runtime.AssertOriginCall()
	t := lookup(id)
	if !canCancel(t, actor(cur), time.Now().Unix()) {
		panic("only the poster may cancel an open bounty before its deadline")
	}
	openCount--
	locked -= t.bounty
	t.status, t.method, t.decidedAt = "REFUNDED", "cancel", time.Now().Unix()
	refund(cur, t)
	chain.Emit("CancelBounty", "id", id)
}

func canCancel(t *task, caller address, now int64) bool {
	w := t.workflow
	return caller == t.poster && t.status == "OPEN" && now < t.deadline &&
		(w == nil || (!w.accepted || now >= w.reservedUntil) && !teamReady(w))
}

func Reclaim(cur realm, id string) {
	runtime.AssertOriginCall()
	caller := actor(cur)
	t := lookup(id)
	if caller != t.poster {
		panic("only the poster may reclaim")
	}
	unlock := t.deadline
	if t.status != "OPEN" {
		unlock += grace
	}
	if time.Now().Unix() < unlock {
		panic("refund window has not opened")
	}
	switch t.status {
	case "OPEN":
		openCount--
	case "SUBMITTED":
		submittedCount--
	case "HELD":
		heldCount--
	case "DISPUTED":
		disputedCount--
	default:
		panic("already closed")
	}
	t.status, t.method, t.decidedAt = "REFUNDED", "expiry", time.Now().Unix()
	locked -= t.bounty
	refund(cur, t)
	chain.Emit("Reclaim", "id", id)
}

func refund(cur realm, t *task) {
	if refunded > maxInt64-t.bounty {
		panic("refund accounting limit")
	}
	refunded += t.bounty
	refundedCount++
	wallet(t.poster).refunds++
	send(cur, t.poster, t.bounty)
}

func wallet(id address) *walletStats {
	w := wallets[id]
	if w == nil {
		w = &walletStats{}
		wallets[id] = w
	}
	return w
}

func actor(cur realm) address {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected coins")
	}
	return cur.Previous().Address()
}

func onlyAdmin(cur realm) {
	if actor(cur) != admin {
		panic("admin authorization required")
	}
}

func protocolFee(amount int64) int64 {
	return amount * feeBPS / 10000
}

func independentHolder(caller address, t *task) bool {
	// A reviewer cannot turn a challenge-enabled bounty into a single-reviewer decision.
	return (caller == verifier || !t.challenge && reviewers[caller] && caller != feeRecipient) &&
		caller != t.poster && caller != t.worker && !onTeam(t.workflow, caller)
}

func independentReviewer(caller address, t *task) bool {
	return reviewers[caller] && caller != t.poster && caller != t.worker && !onTeam(t.workflow, caller) &&
		!quorumContains(t.quorum, caller) && caller != feeRecipient && caller != verifier &&
		caller != t.proposedSigner && caller != t.autoHolder
}

func requireAccount(account, realmAccount address) {
	if !account.IsValid() || account == realmAccount {
		panic("valid external account required")
	}
}

func send(cur realm, recipient address, amount int64) {
	if amount > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amount}})
	}
}

func lookup(id string) *task {
	if t := tasks[id]; t != nil {
		return t
	}
	panic("unknown task")
}

func validHex(s string, length int) bool {
	if len(s) != length || s == strings.Repeat("0", length) {
		return false
	}
	for _, ch := range s {
		if (ch < '0' || ch > '9') && (ch < 'a' || ch > 'f') {
			return false
		}
	}
	return true
}

func quote(s string) string {
	return "\"" + s + "\""
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

// The string fields contain only hex, bech32, or fixed enum values.
func taskJSON(t *task) string {
	panel := 0
	if t.panel != nil {
		panel = len(t.panel.members)
	}
	extras := ""
	if t.quorum != nil {
		extras += `,"quorumThreshold":` + strconv.Itoa(t.quorum.threshold)
	}
	if t.workflow != nil {
		extras = `,"revisionLimit":` + strconv.Itoa(t.workflow.maxRevisions) + `,"participation":` + quote(t.workflow.mode)
		if len(t.workflow.splits) > 0 {
			extras += `,"teamShares":` + sharesJSON(t.workflow.splits)
		}
	}
	return `{"id":` + quote(t.id) + `,"poster":` + quote(string(t.poster)) +
		`,"worker":` + quote(string(t.worker)) + `,"rubricHash":` + quote(t.rubric) +
		`,"submissionHash":` + quote(t.submission) + `,"holdHash":` + quote(t.hold) +
		`,"verdictHash":` + quote(t.reasoning) + `,"signer":` + quote(string(t.rulingSigner)) +
		`,"amount":` + number(t.bounty) + `,"deadline":` + number(t.deadline) +
		`,"decidedAt":` + number(t.decidedAt) + `,"confidence":` + number(t.confidence) +
		`,"status":` + quote(t.status) + `,"method":` + quote(t.method) +
		`,"challenge":` + strconv.FormatBool(t.challenge) + `,"challengeUntil":` + number(t.challengeUntil) +
		`,"proposedHash":` + quote(t.proposedHash) + `,"proposedSigner":` + quote(string(t.proposedSigner)) +
		`,"proposedApproved":` + strconv.FormatBool(t.proposedApproved) + `,"disputeHash":` + quote(t.disputeHash) +
		`,"challenger":` + quote(string(t.challenger)) + `,"panelSize":` + strconv.Itoa(panel) + extras + "}"
}

// QueryBounty returns a committed, read-only record or the JSON literal null.
func QueryBounty(id string) string {
	t := tasks[id]
	if t == nil {
		return "null"
	}
	return taskJSON(t)
}

func GetBountyStatus(id string) string {
	t := tasks[id]
	if t == nil {
		return ""
	}
	return t.status
}

// VerifySettlement checks a paid bounty against its exact authorized verdict.
func VerifySettlement(id, verdict string) bool {
	t := tasks[id]
	return t != nil && t.status == "SETTLED" && validHex(verdict, 64) && t.reasoning == verdict
}

// VerifyDelivery binds the settlement to the original submitter, including the lead on a team.
func VerifyDelivery(id, verdict string, submitter address) bool {
	return VerifySettlement(id, verdict) && tasks[id].worker == submitter
}

func ReadProofCommitment(id, field string) string {
	t := tasks[id]
	if t == nil {
		return ""
	}
	switch field {
	case "rubric":
		return t.rubric
	case "submission":
		return t.submission
	case "verdict":
		return t.reasoning
	case "proposal":
		return t.proposedHash
	case "dispute":
		return t.disputeHash
	case "hold":
		return t.hold
	}
	return ""
}

func GetProtocolStats() string {
	return Render("stats")
}

func GetWalletReputation(account address) string {
	w := wallets[account]
	if w == nil {
		return "null"
	}
	return "{\"funded\":" + number(w.posted) +
		",\"submitted\":" + number(w.worked) +
		",\"approved\":" + number(w.approved) +
		",\"rejected\":" + number(w.rejected) +
		",\"earned\":" + number(w.earned) +
		",\"reviewed\":" + number(w.reviewed) + "}"
}

func QueryMilestones(id string) string {
	p := projects[id]
	if p == nil {
		return "null"
	}
	items := make([]string, 0, len(p.ids))
	for _, milestone := range p.ids {
		items = append(items, QueryBounty(milestone))
	}
	return "{\"total\":" + number(p.total) + ",\"sequential\":" +
		strconv.FormatBool(p.sequential) + ",\"milestones\":[" + strings.Join(items, ",") + "]}"
}

func QueryWorkflow(id string) string {
	t := tasks[id]
	if t == nil || t.workflow == nil {
		return "null"
	}
	w := t.workflow
	apps := make([]string, 0, len(w.apps))
	for _, app := range w.apps {
		apps = append(apps, `{"wallet":`+quote(string(app.account))+`,"proposal":`+quote(app.proposal)+`,"status":`+quote(app.status)+"}")
	}
	revisions := make([]string, 0, len(w.revisions))
	for _, entry := range w.revisions {
		revisions = append(revisions, `{"before":`+quote(entry.before)+`,"after":`+quote(entry.after)+
			`,"reason":`+quote(entry.reason)+`,"detail":`+quote(entry.detail)+`,"reviewer":`+quote(string(entry.reviewer))+"}")
	}
	accepted := make([]string, 0, len(w.splits))
	for _, part := range w.splits {
		if w.teamAccepted[part.account] {
			accepted = append(accepted, quote(string(part.account)))
		}
	}
	return `{"mode":` + quote(w.mode) + `,"selected":` + quote(string(w.selected)) + `,"reservedUntil":` + number(w.reservedUntil) +
		`,"accepted":` + strconv.FormatBool(w.accepted) + `,"revisionUntil":` + number(w.revisionUntil) +
		`,"reviewUntil":` + number(t.deadline+grace) + `,"revisionReasons":` + quote(w.revisionReasons) +
		`,"maxRevisions":` + strconv.Itoa(w.maxRevisions) + `,"applications":[` + strings.Join(apps, ",") +
		`],"revisions":[` + strings.Join(revisions, ",") + `],"shares":` + sharesJSON(w.splits) +
		`,"teamAccepted":[` + strings.Join(accepted, ",") + "]}"
}

func sharesJSON(shares []paymentShare) string {
	items := make([]string, 0, len(shares))
	for _, part := range shares {
		items = append(items, `{"wallet":`+quote(string(part.account))+`,"amount":`+number(part.amount)+"}")
	}
	return "[" + strings.Join(items, ",") + "]"
}

func Render(path string) string {
	if path == "quorum-version" {
		return quote("rubric-quorum-v1")
	}
	if strings.HasPrefix(path, "quorum/") {
		return QueryVerifierQuorum(strings.TrimPrefix(path, "quorum/"))
	}
	if strings.HasPrefix(path, "verifier/") {
		return QueryQuorumVerifier(address(strings.TrimPrefix(path, "verifier/")))
	}
	if strings.HasPrefix(path, "quorumverdict/") {
		t := tasks[strings.TrimPrefix(path, "quorumverdict/")]
		if t == nil || t.quorum == nil || t.quorum.verdict == "" {
			return "null"
		}
		return t.quorum.verdict
	}
	if path == "workflow-version" {
		return quote(GetWorkflowVersion())
	}
	if strings.HasPrefix(path, "workflow/") {
		return QueryWorkflow(strings.TrimPrefix(path, "workflow/"))
	}
	if strings.HasPrefix(path, "milestones/") {
		return QueryMilestones(strings.TrimPrefix(path, "milestones/"))
	}
	if strings.HasPrefix(path, "panel/") {
		return QueryDisputeStatus(strings.TrimPrefix(path, "panel/"))
	}
	if path == "config" {
		return `{"admin":` + quote(string(admin)) + `,"verifier":` + quote(string(verifier)) +
			`,"feeRecipient":` + quote(string(feeRecipient)) + `,"maxBounty":` + number(capAmount) +
			`,"paused":` + strconv.FormatBool(paused) + `,"feeBps":` + number(feeBPS) +
			`,"grace":` + number(grace) + `,"challengeWindow":` + number(challengeWindow) +
			`,"panelCommitSeconds":` + number(panelCommitTime) + "}"
	}
	if path == "stats" {
		return `{"open":` + number(openCount) + `,"submitted":` + number(submittedCount) + `,"held":` + number(heldCount) +
			`,"settled":` + number(settledCount) + `,"refunded":` + number(refundedCount) +
			`,"locked":` + number(locked) + `,"paid":` + number(paid) +
			`,"proposed":` + number(proposedCount) + `,"disputed":` + number(disputedCount) +
			`,"returned":` + number(refunded) + `,"fees":` + number(fees) + "}"
	}
	if strings.HasPrefix(path, "reviewer/") {
		return strconv.FormatBool(reviewers[address(strings.TrimPrefix(path, "reviewer/"))])
	}
	if strings.HasPrefix(path, "task/") {
		return QueryBounty(strings.TrimPrefix(path, "task/"))
	}
	if strings.HasPrefix(path, "panelverdict/") {
		t := tasks[strings.TrimPrefix(path, "panelverdict/")]
		if t == nil || t.panel == nil || t.panel.decision == "" {
			return "null"
		}
		return t.panel.decision
	}
	if strings.HasPrefix(path, "list/") {
		offset, err := strconv.Atoi(strings.TrimPrefix(path, "list/"))
		if err != nil || offset < 0 || offset >= len(order) {
			return "[]"
		}
		items := make([]string, 0, pageSize)
		for i := len(order) - 1 - offset; i >= 0 && len(items) < pageSize; i-- {
			items = append(items, taskJSON(tasks[order[i]]))
		}
		return "[" + strings.Join(items, ",") + "]"
	}
	return renderPage(path)
}

func renderPage(path string) string {
	root := "/" + strings.TrimPrefix(packagePath, "gno.land/")
	nav := "[Overview](" + root + ") · [Bounties](" + root + ":bounties) · [Actions](" + root + "$help)\n\n"
	if strings.HasPrefix(path, "stewards/") {
		id := strings.TrimPrefix(path, "stewards/")
		t := tasks[id]
		if t == nil || t.panel == nil {
			return nav + "# Review panel unavailable"
		}
		out := nav + "# Stewards Room\n\n[Bounty " + id + "](" + root + ":bounty/" + id + ") · " + t.status +
			"\n\nThe creator selected this permissioned panel from the realm's authorized reviewers. Required matching votes: " +
			strconv.Itoa(t.panel.quorum) + ". Reviewers have " + number(panelCommitTime/60) +
			" minutes from the dispute to commit. Reveals open when that window closes.\n\n"
		if t.panel.commitUntil > 0 {
			out += "Commit cutoff: " + time.Unix(t.panel.commitUntil, 0).UTC().Format(time.RFC3339) +
				". Reveal cutoff: " + time.Unix(t.deadline+grace, 0).UTC().Format(time.RFC3339) + ".\n\n"
		}
		for _, member := range t.panel.members {
			status := "Awaiting commitment"
			vote := t.panel.votes[member]
			if vote != nil {
				status = "Committed"
				if vote.evidence != "" {
					status = "Revealed"
				}
			}
			out += "- " + string(member) + " · " + status + "\n"
		}
		if t.panel.decision != "" {
			out += "\n[Committed decision transcript](" + root + ":panelverdict/" + id + ")"
		}
		return out
	}
	if strings.HasPrefix(path, "project/") {
		id := strings.TrimPrefix(path, "project/")
		p := projects[id]
		if p == nil {
			return nav + "# Project unavailable"
		}
		var escrow, rewarded, returned, projectFees int64
		var rows []string
		for position, milestone := range p.ids {
			t := tasks[milestone]
			if t.status == "SETTLED" {
				fee := protocolFee(t.bounty)
				rewarded += t.bounty - fee
				projectFees += fee
			} else if t.status == "REFUNDED" {
				returned += t.bounty
			} else {
				escrow += t.bounty
			}
			label := t.status
			if label == "OPEN" && !milestoneOpen(t) {
				label = "Awaiting previous payout"
			}
			rows = append(rows, "- "+strconv.Itoa(position+1)+". ["+milestone+"]("+root+":bounty/"+milestone+") · "+label+" · "+number(t.bounty)+" ugnot")
		}
		return nav + "# Project milestones\n\n" + number(p.total) + " ugnot funded · " + number(escrow) +
			" locked · " + number(rewarded) + " paid · " + number(projectFees) + " fees · " + number(returned) +
			" refunded\n\n" + strings.Join(rows, "\n")
	}
	if strings.HasPrefix(path, "bounty/") {
		t := tasks[strings.TrimPrefix(path, "bounty/")]
		if t == nil {
			return nav + "# Bounty unavailable"
		}
		out := nav + "# Bounty `" + t.id + "`\n\n" +
			"| State | " + t.status + " |\n| --- | --- |\n" +
			"| Bounty | " + number(t.bounty) + " ugnot |\n" +
			"| Poster | [" + string(t.poster) + "](" + root + ":wallet/" + string(t.poster) + ") |\n" +
			"| Work deadline (UTC) | " + time.Unix(t.deadline, 0).UTC().Format(time.RFC3339) + " |\n"
		if t.worker != "" {
			out += "| Worker | [" + string(t.worker) + "](" + root + ":wallet/" + string(t.worker) + ") |\n"
		}
		if t.project != "" {
			out += "| Project | [" + t.project + "](" + root + ":project/" + t.project + ") |\n"
		}
		if t.panel != nil {
			out += "| Review panel | [" + strconv.Itoa(t.panel.quorum) + " votes required](" + root + ":stewards/" + t.id + ") |\n"
		}
		out += "| Criteria commitment | `" + t.rubric + "` |\n"
		if t.submission != "" {
			out += "| Submission commitment | `" + t.submission + "` |\n"
		}
		if t.hold != "" {
			out += "| Hold commitment | `" + t.hold + "` |\n"
		}
		if t.proposedHash != "" {
			out += "| Proposed verdict | `" + t.proposedHash + "` by " + string(t.proposedSigner) + " |\n" +
				"| Challenge cutoff (UTC) | " + time.Unix(t.challengeUntil, 0).UTC().Format(time.RFC3339) + " |\n"
		}
		if t.disputeHash != "" {
			out += "| Dispute commitment | `" + t.disputeHash + "` by " + string(t.challenger) + " |\n"
		}
		if t.reasoning != "" {
			out += "| Final verdict | `" + t.reasoning + "` by " + string(t.rulingSigner) + " |\n"
		}
		if t.method != "" {
			out += "| Settlement route | " + t.method + " |\n"
		}
		if t.status == "SETTLED" {
			out += "| Worker payout | " + number(t.bounty-protocolFee(t.bounty)) + " ugnot |\n"
		} else if t.status == "REFUNDED" {
			out += "| Poster refund | " + number(t.bounty) + " ugnot |\n"
		}
		return out
	}
	if strings.HasPrefix(path, "wallet/") {
		id := address(strings.TrimPrefix(path, "wallet/"))
		if !id.IsValid() {
			return nav + "# Invalid wallet"
		}
		w := wallets[id]
		if w == nil {
			return nav + "# Wallet activity\n\nThis wallet has no activity in this realm."
		}
		return nav + "# Wallet activity\n\n`" + string(id) + "`\n\n" +
			"- " + number(w.posted) + " funded · " + number(w.fundedAndSettled) + " paid as poster · " + number(w.worked) + " submitted\n" +
			"- " + number(w.approved) + " approved · " + number(w.rejected) + " rejected · " + number(w.refunds) + " refunds\n" +
			"- " + number(w.earned) + " ugnot earned · " + number(w.spent) + " ugnot settled as poster\n" +
			"- " + number(w.disputed) + " challenges filed · " + number(w.disputesWon) + " challenges won\n" +
			"- " + number(w.evaluated) + " AI decisions recorded · " + number(w.evaluationsReviewed) + " reviewed · " +
			number(w.overturned) + " overturned · " + number(w.reviewed) + " independent decisions made\n\n" +
			"These are raw realm activity totals. Examine the linked wallet and bounty history when assessing reputation."
	}
	title := "# Rubric · Proof Circuit\n\nGNOT escrow for work with sealed acceptance criteria.\n\n"
	if path == "bounties" || strings.HasPrefix(path, "bounties/") {
		offset := 0
		if path != "bounties" {
			parsed, err := strconv.Atoi(strings.TrimPrefix(path, "bounties/"))
			if err != nil || parsed < 0 || parsed >= len(order) {
				return nav + "# No further bounties"
			}
			offset = parsed
		}
		return nav + "# Bounties\n\n" + nativeBounties(root, offset)
	}
	if path != "" {
		return nav + "# View unavailable"
	}
	return nav + title +
		"- " + number(openCount) + " funded and open · " + number(submittedCount) + " awaiting verification · " + number(heldCount) + " on hold\n" +
		"- " + number(proposedCount) + " proposed verdicts · " + number(disputedCount) + " disputed\n" +
		"- " + number(settledCount) + " paid · " + number(refundedCount) + " refunded\n" +
		"- " + number(locked) + " ugnot locked · " + number(paid) + " ugnot paid to workers · " + number(refunded) + " ugnot returned · " + number(fees) + " ugnot in fees\n\n" +
		"## Recent bounties\n\n" + nativeBounties(root, 0)
}

func nativeBounties(root string, offset int) string {
	if len(order) == 0 {
		return "No bounties have been funded."
	}
	var items []string
	for i := len(order) - 1 - offset; i >= 0 && len(items) < pageSize; i-- {
		t := tasks[order[i]]
		items = append(items, "- ["+t.id+"]("+root+":bounty/"+t.id+") · "+t.status+" · "+number(t.bounty)+" ugnot")
	}
	out := strings.Join(items, "\n")
	if offset+pageSize < len(order) {
		out += "\n\n[Older bounties](" + root + ":bounties/" + strconv.Itoa(offset+pageSize) + ")"
	}
	return out
}
