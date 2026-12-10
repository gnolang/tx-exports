package bench

import (
	"strconv"

	"chain"
)

// RejectWork moves a submitted job into dispute at the client's request.
func RejectWork(cur realm, jobID int, reasonHash string) {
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
	if chainHeight() >= reviewDeadline(job) {
		panic(ErrReviewWindowClosed)
	}
	if !isLowerHex64(reasonHash) {
		panic(ErrInvalidHash)
	}

	job.DisputeReasonHash = reasonHash
	job.State = JobDisputed
	job.DisputeDeadline = addHeight(chainHeight(), job.ReviewWindowBlocks)
	recordDispute(job)

	chain.Emit(
		"WorkRejected",
		"jobID", strconv.Itoa(jobID),
		"client", job.Client.String(),
		"reasonHash", reasonHash,
		"disputeDeadline", strconv.FormatInt(job.DisputeDeadline, 10),
	)
}

// RaiseDispute moves an assigned or submitted job into dispute. Only the
// client or the accepted freelancer may call it.
func RaiseDispute(cur realm, jobID int, reasonHash string) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobAssigned && job.State != JobSubmitted {
		panic(ErrDisputeNotAllowed)
	}
	winner := acceptedBid(job)
	caller := cur.Previous().Address()
	if caller != job.Client && caller != winner.Freelancer {
		panic(ErrUnauthorized)
	}
	if !isLowerHex64(reasonHash) {
		panic(ErrInvalidHash)
	}
	if job.State == JobSubmitted && chainHeight() >= reviewDeadline(job) {
		panic(ErrReviewWindowClosed)
	}

	job.DisputeReasonHash = reasonHash
	job.State = JobDisputed
	job.DisputeDeadline = addHeight(chainHeight(), job.ReviewWindowBlocks)
	recordDispute(job)

	chain.Emit(
		"DisputeRaised",
		"jobID", strconv.Itoa(jobID),
		"raisedBy", caller.String(),
		"reasonHash", reasonHash,
		"disputeDeadline", strconv.FormatInt(job.DisputeDeadline, 10),
	)
}

// ResolveDispute settles a disputed job before the dispute deadline. The
// arbiter chooses the escrow split and whether the bond is forfeited.
func ResolveDispute(cur realm, jobID int, clientShareBps int64, bondToClient bool) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobDisputed {
		panic(ErrJobNotDisputed)
	}
	if cur.Previous().Address() != job.Arbiter {
		panic(ErrUnauthorized)
	}
	if chainHeight() >= job.DisputeDeadline {
		panic(ErrDisputeWindowClosed)
	}
	if clientShareBps < 0 || clientShareBps > 10000 {
		panic(ErrInvalidBps)
	}
	winner := acceptedBid(job)
	clientShare, freelancerShare := splitEscrow(job.Escrow, clientShareBps)
	settleWork(cur, job, winner, freelancerShare, clientShare, bondToClient, "disputed")

	chain.Emit(
		"DisputeResolved",
		"jobID", strconv.Itoa(jobID),
		"clientShareBps", strconv.FormatInt(clientShareBps, 10),
		"bondToClient", boolString(bondToClient),
	)
}

// ResolveDisputeTimeout settles a disputed job after the arbiter window. Any
// user may call it; the escrow is split 50/50 and the bond returns to the
// freelancer.
func ResolveDisputeTimeout(cur realm, jobID int) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if job.State != JobDisputed {
		panic(ErrJobNotDisputed)
	}
	if chainHeight() < job.DisputeDeadline {
		panic(ErrDeadlineNotReached)
	}
	winner := acceptedBid(job)
	clientShare, freelancerShare := splitEscrow(job.Escrow, 5000)
	settleWork(cur, job, winner, freelancerShare, clientShare, false, "dispute_timeout")

	chain.Emit(
		"DisputeTimeoutResolved",
		"jobID", strconv.Itoa(jobID),
		"clientShare", strconv.FormatInt(clientShare, 10),
		"freelancerShare", strconv.FormatInt(freelancerShare, 10),
	)
}
