package bench

import (
	"strconv"

	"chain"
)

// SubmitWork records the accepted freelancer's deliverable hash. Late work is
// accepted; settlement records the lateness.
func SubmitWork(cur realm, jobID int, deliverableHash string) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobAssigned {
		panic(ErrJobNotAssigned)
	}
	winner := acceptedBid(job)
	if cur.Previous().Address() != winner.Freelancer {
		panic(ErrUnauthorized)
	}
	if !isLowerHex64(deliverableHash) {
		panic(ErrInvalidHash)
	}

	job.SubmittedHeight = chainHeight()
	job.DeliverableHash = deliverableHash
	job.State = JobSubmitted

	chain.Emit(
		"WorkSubmitted",
		"jobID", strconv.Itoa(jobID),
		"freelancer", winner.Freelancer.String(),
		"deliverableHash", deliverableHash,
		"late", boolString(submittedLate(job)),
	)
}

// ApproveWork settles a submitted job. The freelancer receives the accepted
// bid amount plus the bond; any budget remainder returns to the client.
func ApproveWork(cur realm, jobID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobSubmitted {
		panic(ErrJobNotSubmitted)
	}
	if cur.Previous().Address() != job.Client {
		panic(ErrUnauthorized)
	}
	winner := acceptedBid(job)
	settleWork(cur, job, winner, winner.Amount, job.Escrow-winner.Amount, false, "completed")
}

// ClaimReviewTimeout settles a submitted job when the client has not
// responded within the review window.
func ClaimReviewTimeout(cur realm, jobID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobSubmitted {
		panic(ErrJobNotSubmitted)
	}
	winner := acceptedBid(job)
	if cur.Previous().Address() != winner.Freelancer {
		panic(ErrUnauthorized)
	}
	if chainHeight() < reviewDeadline(job) {
		panic(ErrDeadlineNotReached)
	}
	settleWork(cur, job, winner, winner.Amount, job.Escrow-winner.Amount, false, "completed_by_timeout")
}

// ClaimAbandonment settles an assigned job after the delivery deadline. The
// client recovers the escrow and receives the bond; the freelancer is paid
// nothing and gets an abandoned work record.
func ClaimAbandonment(cur realm, jobID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobAssigned {
		panic(ErrJobNotAssigned)
	}
	if cur.Previous().Address() != job.Client {
		panic(ErrUnauthorized)
	}
	if chainHeight() < job.DeliveryDeadline {
		panic(ErrDeadlineNotReached)
	}
	winner := acceptedBid(job)

	height := chainHeight()
	escrow := job.Escrow
	job.Escrow = 0
	job.State = JobAbandoned
	recordWork(job, winner, 0, height, "abandoned")
	stats.TotalBondForfeited += winner.Bond

	chain.Emit(
		"JobAbandoned",
		"jobID", strconv.Itoa(jobID),
		"client", job.Client.String(),
		"freelancer", winner.Freelancer.String(),
		"escrow", strconv.FormatInt(escrow, 10),
		"bond", strconv.FormatInt(winner.Bond, 10),
	)

	sendUgnot(0, cur, job.Client, escrow)
	sendUgnot(0, cur, job.Client, winner.Bond)
}

// settleWork performs the shared completion path. It validates that the two
// escrow shares add up, writes state and the work record, then sends coins.
func settleWork(cur realm, job *Job, winner *Bid, freelancerAmount, clientAmount int64, bondToClient bool, outcome string) {
	if freelancerAmount < 0 || clientAmount < 0 {
		panic(ErrInternalState)
	}
	if freelancerAmount+clientAmount != job.Escrow {
		panic(ErrInternalState)
	}

	height := chainHeight()
	job.Escrow = 0
	job.State = JobCompleted
	recordWork(job, winner, freelancerAmount, height, outcome)
	if bondToClient {
		stats.TotalBondForfeited += winner.Bond
	}

	bondRecipient := winner.Freelancer
	if bondToClient {
		bondRecipient = job.Client
	}

	chain.Emit(
		"JobCompleted",
		"jobID", strconv.Itoa(job.ID),
		"freelancer", winner.Freelancer.String(),
		"outcome", outcome,
		"amount", strconv.FormatInt(freelancerAmount, 10),
		"bondTo", bondRecipient.String(),
	)

	if freelancerAmount > 0 {
		sendUgnot(0, cur, winner.Freelancer, freelancerAmount)
	}
	if clientAmount > 0 {
		sendUgnot(0, cur, job.Client, clientAmount)
	}
	sendUgnot(0, cur, bondRecipient, winner.Bond)
}

// recordWork writes the single work record for a settled job, indexes it for
// both parties and updates the lifetime aggregates.
func recordWork(job *Job, winner *Bid, amount, height int64, outcome string) {
	rec := &WorkRecord{
		JobID:           job.ID,
		Client:          job.Client,
		Freelancer:      winner.Freelancer,
		Amount:          amount,
		DeliverableHash: job.DeliverableHash,
		CompletedHeight: height,
		Outcome:         outcome,
		Late:            submittedLate(job),
	}
	workRecords[job.ID] = rec
	workIDsByAddress[job.Client] = append(workIDsByAddress[job.Client], job.ID)
	workIDsByAddress[winner.Freelancer] = append(workIDsByAddress[winner.Freelancer], job.ID)

	clientProfile := profileFor(job.Client)
	freelancerProfile := profileFor(winner.Freelancer)
	if outcome == "abandoned" {
		stats.JobsAbandoned++
		return
	}
	stats.JobsCompleted++
	stats.TotalPaid += amount
	clientProfile.ClientPaid += amount
	freelancerProfile.FreelancerJobs++
	freelancerProfile.FreelancerEarned += amount
	if rec.Late {
		freelancerProfile.FreelancerLate++
	}
}
