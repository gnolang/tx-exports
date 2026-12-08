package chapter

import (
	"chain"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// Commit stores a sealed vote: hex(sha256(canonical)), where canonical is
// chapter/v1|<org>|<electionID>|<voter>|<candidate>|<salt>.
// A voter may replace their sealed vote until voting closes.
func Commit(cur realm, orgSlug, electionID, commitment string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	prev := cur.Previous()
	caller := prev.Address()
	if !prev.IsUser() {
		panic(ErrOnlyUsers)
	}

	e := mustElection(orgSlug, electionID)
	now := time.Now().Unix()
	assertNotCancelled(e)
	b := ballotOf(e, caller)
	if phaseOf(e, now) != el.PhaseVoting {
		panic(ErrVotingClosed)
	}
	if !el.IsCommitmentFormat(commitment) {
		panic(ErrBadCommitment)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	kind := "replaced"
	if b.commitment == "" {
		kind = "new"
		e.sealed++
	}
	b.commitment = commitment
	chain.Emit("VoteSealed", "org", orgSlug, "election", electionID, "voter", caller.String(), "kind", kind)
}

// Reveal opens a sealed vote. The contract rebuilds the commitment from the
// caller's address, the candidate and the salt, and compares it with the
// stored one. Only a matching, first reveal for a real candidate is counted.
func Reveal(cur realm, orgSlug, electionID string, candidateAddr address, salt string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	prev := cur.Previous()
	caller := prev.Address()
	if !prev.IsUser() {
		panic(ErrOnlyUsers)
	}

	e := mustElection(orgSlug, electionID)
	now := time.Now().Unix()
	assertNotCancelled(e)
	b := ballotOf(e, caller)
	if phaseOf(e, now) != el.PhaseReveal {
		panic(ErrRevealClosed)
	}
	if b.commitment == "" {
		panic(ErrNoSealedVote)
	}
	if b.choice != "" {
		panic(ErrAlreadyRevealed)
	}
	if err := el.ValidateSalt(salt); err != nil {
		panic(err.Error())
	}
	want := el.Commitment(orgSlug, electionID, caller.String(), candidateAddr.String(), salt)
	if want != b.commitment {
		panic(ErrRevealMismatch)
	}
	cv := e.counts.Get(candidateAddr.String())
	if cv == nil {
		panic(ErrNotCandidate)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	b.choice = candidateAddr.String()
	e.opened++
	e.counts.Set(candidateAddr.String(), cv.(int)+1)
	chain.Emit("VoteOpened", "org", orgSlug, "election", electionID, "voter", caller.String(), "candidate", candidateAddr.String())
}

// ballotOf returns the caller's ballot record, or panics if the caller is
// not on the roll.
func ballotOf(e *election, voter address) *ballot {
	v := e.roll.Get(voter.String())
	if v == nil {
		panic(ErrNotOnRoll)
	}
	return v.(*ballot)
}
