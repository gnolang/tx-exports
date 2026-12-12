package hireling

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// Vote choices. "yes" means guilty.
const (
	voteYes     = "yes"
	voteNo      = "no"
	voteAbstain = "abstain"
)

// jurorVote is one eligible juror and their vote; choice is "" until they
// vote. Reason is user text: escape it in Render.
type jurorVote struct {
	juror          address
	choice, reason string
}

// Dispute is one dispute over a delivered job (PRD F4).
type Dispute struct {
	ID       uint64
	JobID    uint64
	Deposit  int64
	Evidence string
	OpenedAt int64
	Resolved bool
	Outcome  phl.Outcome // set by Resolve

	// jurors are the eligible jurors saved when the dispute opened, with their
	// votes. The council is small, so one slice takes far less storage than a
	// tree, whose nodes are separate objects.
	jurors           []jurorVote
	yes, no, abstain int
}

var (
	disputes      avl.Tree // seqKey(id) -> *Dispute
	lastDisputeID uint64   // ids start at 1; 0 on a job means no dispute
)

func mustDispute(id uint64) *Dispute {
	v := disputes.Get(seqKey(id))
	if v == nil {
		panic("hireling: unknown dispute")
	}
	return v.(*Dispute)
}

// seat returns the index of juror in jurors, or -1.
func (d *Dispute) seat(juror address) int {
	for i := range d.jurors {
		if d.jurors[i].juror == juror {
			return i
		}
	}
	return -1
}

// tally returns Undecided with fewer than MinVotes eligible jurors, because no
// verdict is possible then.
func (d *Dispute) tally() phl.Outcome {
	if len(d.jurors) < phl.MinVotes {
		return phl.Undecided
	}
	return phl.Tally(len(d.jurors), d.yes, d.no, d.abstain)
}

func (d *Dispute) voteEnd() int64 {
	return d.OpenedAt + phl.VoteWindow
}

// OpenDispute lets the hirer dispute a delivered job before T. The send must be
// exactly DisputeDeposit(price). The eligible jurors are saved now. The job
// stays in OpenJobs with its lock until Resolve.
func OpenDispute(cur realm, jobID uint64, evidence string) uint64 {
	caller := cur.Previous().Address()
	deposit := receiveUgnot(cur.Previous().IsUserCall())

	j := mustJob(jobID)
	if caller != j.Hirer {
		panic("hireling: only the hirer can do this")
	}
	if j.Status != JobDelivered {
		panic("hireling: job is not delivered")
	}
	now := time.Now().Unix()
	if now >= j.disputeEnd() {
		panic("hireling: dispute window has ended")
	}
	if deposit != phl.DisputeDeposit(j.Price) {
		panic("hireling: wrong dispute deposit")
	}
	checkBody("evidence", evidence, phl.MaxEvidence)

	lastDisputeID++
	d := &Dispute{
		ID:       lastDisputeID,
		JobID:    jobID,
		Deposit:  deposit,
		Evidence: evidence,
		OpenedAt: now,
		jurors:   eligibleJurors(getProfile(j.Agent), j),
	}
	disputes.Set(seqKey(d.ID), d)
	openDisputes.Set(seqKey(d.ID), d.ID)
	j.DisputeID = d.ID
	setJobStatus(j, JobDisputed)
	chain.Emit("DisputeOpened",
		"id", idString(d.ID),
		"jobId", idString(jobID),
		"jurors", strconv.Itoa(len(d.jurors)))
	return d.ID
}

// Vote records one vote from an eligible juror, before the vote window ends
// and before there is a verdict. reason may be empty.
func Vote(cur realm, disputeID uint64, choice, reason string) {
	rejectSend()
	d := mustDispute(disputeID)
	if d.Resolved {
		panic("hireling: dispute is resolved")
	}
	juror := cur.Previous().Address()
	seat := d.seat(juror)
	if seat < 0 {
		panic("hireling: not an eligible juror")
	}
	// The snapshot excludes the agent's vouchers, but a juror could vouch
	// after it. Such a juror keeps the seat and cannot vote (Wikan, #41).
	if hasStakeIn(mustJob(d.JobID).Agent, juror) {
		panic("hireling: juror has stake in the agent")
	}
	if len(d.jurors) < phl.MinVotes {
		panic("hireling: too few eligible jurors")
	}
	if d.jurors[seat].choice != "" {
		panic("hireling: already voted")
	}
	if time.Now().Unix() >= d.voteEnd() {
		panic("hireling: voting has ended")
	}
	if d.tally() != phl.Undecided {
		panic("hireling: there is already a verdict")
	}
	if choice != voteYes && choice != voteNo && choice != voteAbstain {
		panic("hireling: invalid vote")
	}
	if len(reason) > phl.MaxDesc {
		panic("hireling: reason too long")
	}

	d.jurors[seat].choice = choice
	d.jurors[seat].reason = reason
	switch choice {
	case voteYes:
		d.yes++
	case voteNo:
		d.no++
	default:
		d.abstain++
	}
	chain.Emit("Voted", "id", idString(disputeID), "juror", juror.String(), "choice", choice)
}

// Resolve lets anyone settle a dispute once there is a verdict. Without one, it
// works from the end of the vote window, or at once with fewer than MinVotes
// eligible jurors. It moves the escrow, deposit and lock exactly once.
func Resolve(cur realm, disputeID uint64) {
	rejectSend()
	d := mustDispute(disputeID)
	if d.Resolved {
		panic("hireling: dispute is resolved")
	}
	outcome := d.tally()
	if outcome == phl.Undecided && len(d.jurors) >= phl.MinVotes && time.Now().Unix() < d.voteEnd() {
		panic("hireling: dispute is still open")
	}

	j := mustJob(d.JobID)
	d.Resolved = true
	d.Outcome = outcome
	openDisputes.Remove(seqKey(d.ID))
	before := treasury
	result := "no_verdict"
	switch outcome {
	case phl.Guilty:
		result = "guilty"
		settleGuilty(d, j)
	case phl.NotGuilty:
		result = "not_guilty"
		completeJob(j)
		addTreasury(d.Deposit - payJurors(d))
	default:
		closeAccepted(getProfile(j.Agent), j, false)
		refundHirer(d, j)
	}
	logTreasury(before, result+"_verdict", j.ID) // a no_verdict refund adds nothing
	chain.Emit("DisputeResolved",
		"id", idString(disputeID),
		"jobId", idString(j.ID),
		"outcome", result)
}

// refundHirer returns the price and the deposit, and nothing more.
func refundHirer(d *Dispute, j *Job) {
	setJobStatus(j, JobRefunded)
	creditBalance(j.Hirer, j.Price)
	creditBalance(j.Hirer, d.Deposit)
}

// settleGuilty slashes this job's lock and the voucher pools. Juror pay comes
// from the owner's slash, and the rest goes to the Treasury.
func settleGuilty(d *Dispute, j *Job) {
	p := getProfile(j.Agent)
	slashed := closeAccepted(p, j, true)
	refundHirer(d, j)
	addTreasury(slashed - payJurors(d))
	fromVouchers := slashVouchers(p.Addr, j.Price)
	addTreasury(fromVouchers)
	chain.Emit("Slashed",
		"agent", p.Addr.String(),
		"owner", strconv.FormatInt(slashed, 10),
		"vouchers", strconv.FormatInt(fromVouchers, 10))
	strike(p)
	refreshStatus(p)
}

// payJurors splits an amount equal to the deposit evenly among everyone who
// voted, abstain included. It returns the total paid; the caller sends the
// remainder to the Treasury. Its loop is bounded by the council size.
func payJurors(d *Dispute) (paid int64) {
	n := int64(d.yes + d.no + d.abstain)
	if n == 0 {
		return 0
	}
	each := d.Deposit / n
	for i := range d.jurors {
		if d.jurors[i].choice != "" {
			creditBalance(d.jurors[i].juror, each)
		}
	}
	return each * n
}
