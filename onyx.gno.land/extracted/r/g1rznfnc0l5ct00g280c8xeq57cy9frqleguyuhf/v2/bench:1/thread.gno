package bench

import (
	"strconv"

	"chain"
)

// AnchorThread records an on-chain commitment to the head of a job's off-chain
// message thread. The messages themselves live off chain and link to their
// predecessor by hash, so one anchored head commits to the whole history.
// Only the job's client, its accepted freelancer and its arbiter may anchor.
// Anchoring is idempotent-safe: the same head cannot be recorded twice.
func AnchorThread(cur realm, jobID int, head string) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	if !cur.Previous().IsUserCall() {
		panic(ErrNotUserCall)
	}
	ensureInit()

	job := jobs[jobID]
	if job == nil {
		panic(ErrJobNotFound)
	}
	if !isLowerHex64(head) {
		panic(ErrInvalidHash)
	}
	caller := cur.Previous().Address()
	if !isThreadParticipant(job, caller) {
		panic(ErrUnauthorized)
	}

	anchors := threadAnchors[jobID]
	if len(anchors) >= MaxThreadAnchors {
		panic(ErrThreadFull)
	}
	for i := 0; i < len(anchors); i++ {
		if anchors[i].Head == head {
			panic(ErrThreadAnchorRepeated)
		}
	}

	height := chainHeight()
	threadAnchors[jobID] = append(anchors, &ThreadAnchor{Head: head, By: caller, Height: height})

	chain.Emit(
		"ThreadAnchored",
		"jobID", strconv.Itoa(jobID),
		"by", caller.String(),
		"head", head,
		"height", strconv.FormatInt(height, 10),
	)
}

// isThreadParticipant reports whether addr is a party to the job's thread.
func isThreadParticipant(job *Job, addr address) bool {
	if addr == job.Client || addr == job.Arbiter {
		return true
	}
	if job.AcceptedBidID > 0 && addr == acceptedBid(job).Freelancer {
		return true
	}
	return false
}
