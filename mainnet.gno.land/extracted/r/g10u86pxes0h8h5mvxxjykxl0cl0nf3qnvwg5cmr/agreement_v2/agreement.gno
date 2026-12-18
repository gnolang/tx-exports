// Package agreement is the starter pattern: a named fulfiller reports a measured
// value against a clause, and the realm decides. It makes no model call, fetches
// nothing, holds no key and moves no value — the decision is deterministic and
// the whole point is that a stranger can watch it happen.
//
// Three shared authorities are wired in, each answering a question the pattern already had. A
// grant says who may report in the fulfiller's place, and that a delegate never decides alone. An
// approval says how many of the named countersigners must agree before a delegated report becomes
// the decision. A dispute says what happens when either party says the decision was wrong: one
// named adjudicator, a deadline, and an `undecided` outcome for the deadline nobody met.
package agreement_v2

import (
	"strconv"
	"strings"

	"chain/runtime"

	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/approvals"
	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/disputes"
	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/evidence"
	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/grants"
	"gno.land/p/g10u86pxes0h8h5mvxxjykxl0cl0nf3qnvwg5cmr/schedule"
)

const clause = "Accept the report if the measured value is at most 100."

const limit = 100

// The states a job can be read in. `reported` is a report that arrived from a delegate and is
// waiting for consent; `contested` holds a decision that no longer stands as final; `overturned`
// and `undecided` are the two ways a contest ends without the original decision standing.
const (
	statePending    = "pending"
	stateReported   = "reported"
	stateAccepted   = "accepted"
	stateRejected   = "rejected"
	stateContested  = "contested"
	stateOverturned = "overturned"
	stateUndecided  = "undecided"
)

type Job struct {
	ID        int
	State     string
	Key       string
	Requester address
	Fulfiller address
	Deadline  int64
	Observed  int
	Answer    string
	// Payload binds the reported answer to the digest the reporter read, so a later reader can ask
	// whether the answer it is looking at is the one that was accepted.
	Payload evidence.Claim
	// Decision is the same decision as a schedule transition: due the moment the job is opened,
	// fired once when the report is recorded, and able to say how many windows the job waited.
	Decision schedule.Transition

	// DecidedAt is the height the standing decision landed, which is what a contest window is
	// measured from. Stands is that decision while a contest holds it: a contested job has to be
	// able to say what it was.
	DecidedAt int64
	Stands    string

	// Delegation is authority to report without deciding, and Report is the consent such a report
	// waits for. Both exist from the moment of delegation so a reader can see the consent that will
	// be needed before any report arrives.
	Delegation grants.Grant
	Delegated  bool
	Report     approvals.Proposal

	// Dispute is the one contest a job may have. Contested is separate from Dispute.State()
	// because a dispute that ended still leaves the job decided by it.
	Dispute   disputes.Dispute
	Contested bool
}

var jobs []Job
var lastID int
var accepted int

func indexOf(id int) int {
	for i := 0; i < len(jobs); i++ {
		if jobs[i].ID == id {
			return i
		}
	}
	panic("unknown request id")
}

func requireUserCall(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("caller must be the transaction signer")
	}
	return caller.Address()
}

// Request opens a job and names the only address that may fulfill it.
func Request(cur realm, key string, fulfiller string, deadlineBlocks int) int {
	requester := requireUserCall(cur)
	if len(key) > 64 {
		panic("invalid key")
	}
	if key != "" {
		for i := 0; i < len(jobs); i++ {
			if jobs[i].Key == key {
				panic("window already requested")
			}
		}
	}
	target := address(fulfiller)
	if !target.IsValid() {
		panic("invalid fulfiller address")
	}
	if deadlineBlocks < 1 || deadlineBlocks > 100000 {
		panic("invalid deadline")
	}
	lastID++
	deadline := runtime.ChainHeight() + int64(deadlineBlocks)
	jobs = append(jobs, Job{
		ID:        lastID,
		State:     "pending",
		Key:       key,
		Requester: requester,
		Fulfiller: target,
		Deadline:  deadline,
		Decision:  schedule.New("job-"+strconv.Itoa(lastID), runtime.ChainHeight()),
	})
	return lastID
}

// Fulfill records a report. Only the named fulfiller may call it, and the realm,
// not the caller, decides the outcome.
//
// A delegate holding an active grant may report in the fulfiller's place, and that report does not
// decide: it moves the job to `reported` and waits for the countersignature the delegation named.
// One transaction still decides a job reported by its own fulfiller, so the simple path is
// unchanged.
func Fulfill(cur realm, id int, observed int, answer string) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	delegated := false
	if caller != job.Fulfiller {
		if !job.Delegated || job.Delegation.Subject != caller {
			panic("unauthorized fulfiller")
		}
		delegated = true
	}
	if job.State != statePending {
		panic("request is not pending")
	}
	height := runtime.ChainHeight()
	if height > job.Deadline {
		panic("deadline passed")
	}
	if observed < 0 || observed > 1000000 {
		panic("invalid observation")
	}
	if len(answer) > 512 {
		panic("answer too long")
	}
	if delegated {
		// The library's refusal names the height that decided, so an expired or revoked grant is
		// refused with the fact rather than with a second copy of the rule.
		job.Delegation.Consume(height)
	}
	jobs[index].Observed = observed
	jobs[index].Answer = answer
	if delegated {
		jobs[index].State = stateReported
		return
	}
	decide(index, height)
}

// decide applies the clause. It is the only place a job's outcome is set, so a report that arrives
// directly and one that arrives through a delegation cannot be judged by different rules.
func decide(index int, height int64) {
	jobs[index].Decision = jobs[index].Decision.Fire(height)
	if jobs[index].Observed <= limit {
		jobs[index].State = stateAccepted
		accepted++
	} else {
		jobs[index].State = stateRejected
	}
	jobs[index].DecidedAt = height
}

func renderJob(job Job) string {
	return "id=" + strconv.Itoa(job.ID) +
		"\nstate=" + job.State +
		"\nkey=" + job.Key +
		"\nrequester=" + job.Requester.String() +
		"\nfulfiller=" + job.Fulfiller.String() +
		"\ndeadline_height=" + strconv.FormatInt(job.Deadline, 10) +
		"\nclause=" + clause +
		"\nobserved=" + strconv.Itoa(job.Observed) +
		"\nanswer=" + job.Answer +
		"\naccepted=" + strconv.Itoa(accepted) +
		"\nrequests=" + strconv.Itoa(lastID) +
		"\nstands=" + job.Stands +
		"\ndecided_height=" + strconv.FormatInt(job.DecidedAt, 10) +
		"\ndelegation=" + delegationText(job) +
		"\nreport=" + reportText(job) +
		"\ncontest=" + contestText(job)
}

// The three reads below answer with "none" rather than an empty field, so a value that is absent is
// distinguishable from a value that failed to render.
func delegationText(job Job) string {
	if !job.Delegated {
		return "none"
	}
	return job.Delegation.Subject.String() + " " + job.Delegation.Status(runtime.ChainHeight())
}

func reportText(job Job) string {
	if !job.Delegated {
		return "none"
	}
	return job.Report.State() + " " + strconv.Itoa(job.Report.Count()) + "/" +
		strconv.Itoa(job.Report.Threshold)
}

func contestText(job Job) string {
	if !job.Contested {
		return "none"
	}
	if job.Dispute.Outcome == "" {
		return job.Dispute.State()
	}
	return job.Dispute.State() + " " + job.Dispute.Outcome
}

// Render is the gnoweb view: the latest job as key=value, or one job by id.
func Render(path string) string {
	if path == "" {
		if lastID == 0 {
			return "id=0\nstate=\nclause=" + clause + "\naccepted=0\nrequests=0"
		}
		return renderJob(jobs[lastID-1])
	}
	id, err := strconv.Atoi(strings.TrimSpace(path))
	if err != nil || id < 1 || id > lastID {
		return "not found"
	}
	return renderJob(jobs[id-1])
}

// Waited answers how many windows of `window` heights the job sat open before it was decided, in the
// schedule package's sentence: a report that cannot say how long it took cannot be priced.
func Waited(cur realm, id int, window int) string {
	index := indexOf(id)
	if window < 1 {
		panic("a window must be a positive number of heights")
	}
	return jobs[index].Decision.MissedMessage(runtime.ChainHeight(), int64(window))
}

// BindPayload ties an accepted answer to the digest its reporter read. Only the named fulfiller may
// bind, and only after a decision: a digest that arrives before the answer is a guess about it.
func BindPayload(cur realm, id int, digest string) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if caller != job.Fulfiller {
		panic("unauthorized fulfiller")
	}
	if job.State == statePending || job.State == stateReported {
		panic("there is no decision to bind a payload to")
	}
	jobs[index].Payload = evidence.Bind("job-"+strconv.Itoa(id)+" answer", digest, 1, true)
}

// PayloadState is "bound" or "unbound": the read a stranger uses before trusting the answer.
func PayloadState(cur realm, id int) string {
	index := indexOf(id)
	return jobs[index].Payload.State()
}

// CheckPayload refuses when the digest presented now is not the one that was bound.
func CheckPayload(cur realm, id int, digest string) string {
	index := indexOf(id)
	jobs[index].Payload.Check(digest)
	return "bound"
}

// Status is the crossing read another realm uses to observe a job.
func Status(cur realm, id int) string {
	index := indexOf(id)
	return jobs[index].State + " " + strconv.Itoa(jobs[index].Observed)
}

// splitAddresses reads the countersignature set a transaction passes as one string. A transaction
// argument is a string, so the set arrives comma-separated; a malformed entry is refused by name
// rather than dropped, because a dropped countersigner silently lowers a threshold.
func splitAddresses(list string) []address {
	parts := strings.Split(list, ",")
	out := make([]address, 0, len(parts))
	for i := 0; i < len(parts); i++ {
		text := strings.TrimSpace(parts[i])
		if text == "" {
			continue
		}
		who := address(text)
		if !who.IsValid() {
			panic("invalid countersigner address: " + text)
		}
		out = append(out, who)
	}
	if len(out) == 0 {
		panic("a delegated report needs at least one countersigner")
	}
	return out
}

// Delegate puts a second reporter in front of the job without giving the decision away.
//
// The named fulfiller stays the only address that decides alone. A delegate reports, and the report
// becomes the decision only when `threshold` of the named countersigners have approved it. The
// authority is a grant: it has a scope, an expiry height, and a granter who can take it back.
func Delegate(cur realm, id int, to string, expiryBlocks int, countersign string, threshold int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if caller != job.Fulfiller {
		panic("only the named fulfiller may delegate")
	}
	if job.State != statePending {
		panic("only a pending job can be delegated")
	}
	subject := address(to)
	if !subject.IsValid() {
		panic("invalid delegate address")
	}
	if subject == job.Requester || subject == job.Fulfiller {
		panic("a party cannot be the other party's delegate")
	}
	if expiryBlocks < 1 || expiryBlocks > 100000 {
		panic("invalid delegation expiry")
	}
	approvers := splitAddresses(countersign)
	height := runtime.ChainHeight()
	grant := grants.New(subject, "fulfill:"+strconv.Itoa(id), caller, height+int64(expiryBlocks))
	if job.Delegated {
		if job.Delegation.Same(grant) {
			panic("delegation already granted to " + subject.String())
		}
		panic("job is already delegated")
	}
	// The proposal is built before anything is written: a refused countersignature set must leave
	// the job exactly as it found it.
	proposal := approvals.NewProposal("job-"+strconv.Itoa(id)+"-report", subject, approvers,
		threshold)
	jobs[index].Delegation = grant
	jobs[index].Delegated = true
	jobs[index].Report = proposal
}

// RevokeDelegation is the granter taking the act back. The grant keeps its revocation height, so a
// delegate refused afterwards is refused with the height that stopped it.
func RevokeDelegation(cur realm, id int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if !job.Delegated {
		panic("this job has no delegation")
	}
	if caller != job.Delegation.Granter {
		panic("only the granter may revoke a delegation")
	}
	jobs[index].Delegation = job.Delegation.Revoke(runtime.ChainHeight())
}

// GrantState is active, expired or revoked, or none when the job was never delegated.
func GrantState(cur realm, id int) string {
	index := indexOf(id)
	job := jobs[index]
	if !job.Delegated {
		return "none"
	}
	return job.Delegation.Status(runtime.ChainHeight())
}

// ApproveReport records one countersignature. The decision lands in the transaction that completes
// the threshold, and it is the same decision a direct report would have produced.
func ApproveReport(cur realm, id int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if !job.Delegated {
		panic("this job has no delegation")
	}
	if job.State != stateReported {
		panic("there is no report waiting for approval")
	}
	jobs[index].Report = job.Report.Approve(caller)
	if jobs[index].Report.Approved() {
		jobs[index].Report = jobs[index].Report.Execute()
		decide(index, runtime.ChainHeight())
	}
}

// WithdrawApproval takes one yes back. The library refuses after the decision has executed, which
// is the fact a withdrawal after the fact should be told.
func WithdrawApproval(cur realm, id int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if !job.Delegated {
		panic("this job has no delegation")
	}
	jobs[index].Report = job.Report.Revoke(caller)
}

// ReportState is the counter proposal as `pending 1/2`, or none.
func ReportState(cur realm, id int) string {
	return reportText(jobs[indexOf(id)])
}

// Contest asks one named adjudicator to review a decision.
//
// Either party may open it, once, and only inside the window measured from the decision. A contested
// acceptance stops counting as a standing one at the moment it is contested, because a reader
// counting acceptances is counting decisions that hold.
func Contest(cur realm, id int, adjudicator string, reasonDigest string, windowBlocks int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if caller != job.Requester && caller != job.Fulfiller {
		panic("only a party to the job may contest it")
	}
	if job.Contested {
		panic("the job was already contested")
	}
	if job.State != stateAccepted && job.State != stateRejected {
		panic("there is no decision to contest")
	}
	if windowBlocks < 1 || windowBlocks > 100000 {
		panic("invalid contest window")
	}
	height := runtime.ChainHeight()
	deadline := job.DecidedAt + int64(windowBlocks)
	if height > deadline {
		panic("the contest window closed at height " + strconv.FormatInt(deadline, 10))
	}
	judge := address(adjudicator)
	if !judge.IsValid() {
		panic("invalid adjudicator address")
	}
	stands := job.State
	jobs[index].Dispute = disputes.New("job-"+strconv.Itoa(id)+" decision", caller, judge,
		reasonDigest, deadline)
	jobs[index].Contested = true
	jobs[index].Stands = stands
	jobs[index].State = stateContested
	if stands == stateAccepted {
		accepted--
	}
}

// Resolve records the adjudicator's decision. Upheld means the decision does not stand, and it is
// named `overturned` rather than flipped to the opposite answer: a reader can then tell a job the
// realm rejected from a job whose rejection was set aside.
func Resolve(cur realm, id int, outcome string) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if !job.Contested {
		panic("there is no contest to resolve")
	}
	height := runtime.ChainHeight()
	jobs[index].Dispute = job.Dispute.Resolve(caller, outcome, height)
	if outcome == disputes.Upheld {
		jobs[index].State = stateOverturned
		return
	}
	// Dismissed: the standing decision holds, and a standing acceptance counts again.
	jobs[index].State = job.Stands
	if job.Stands == stateAccepted {
		accepted++
	}
}

// CloseUndecided closes a contest the adjudicator let pass. `undecided` is neither accepted nor
// rejected: the reader is told nobody decided, which is a different fact from a refusal.
func CloseUndecided(cur realm, id int) {
	caller := requireUserCall(cur)
	index := indexOf(id)
	job := jobs[index]
	if !job.Contested {
		panic("there is no contest to close")
	}
	jobs[index].Dispute = job.Dispute.CloseUnresolved(caller, runtime.ChainHeight())
	jobs[index].State = stateUndecided
}

// DisputeState is `open`, `resolved`, `undecided` with its outcome, or none.
func DisputeState(cur realm, id int) string {
	return contestText(jobs[indexOf(id)])
}
