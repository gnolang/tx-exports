package chapter

import (
	"chain"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// AddCandidate lets the officer put a voter forward as a candidate, with the
// name voters will pick from. The candidate must be on the roll and the
// election must be in Nomination. Each address and each name can be used
// once, so voters never have to tell two entries apart.
func AddCandidate(cur realm, orgSlug, electionID string, candidateAddr address, name string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	e := mustElection(orgSlug, electionID)
	if caller != e.officer {
		panic(ErrNotOfficer)
	}
	now := time.Now().Unix()
	assertNotCancelled(e)
	if phaseOf(e, now) != el.PhaseNomination {
		panic(ErrNominationClosed)
	}
	if !candidateAddr.IsValid() {
		panic(ErrBadAddress)
	}
	key := candidateAddr.String()
	if !e.roll.Has(key) {
		panic(ErrCandidateNotOnRoll)
	}
	if e.candidates.Has(key) {
		panic(ErrAlreadyCandidate)
	}
	if err := el.ValidateText(name, el.MaxNameLen); err != nil {
		panic("name: " + err.Error())
	}
	if candidateNameTaken(e, name) {
		panic(ErrNameTaken)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	e.candidates.Set(key, &candidate{
		addr:    candidateAddr,
		name:    name,
		addedAt: now,
	})
	e.counts.Set(key, 0)
	chain.Emit("CandidateAdded", "org", orgSlug, "election", electionID, "candidate", key, "name", name)
}

// candidateNameTaken compares names exactly. Candidate lists are short, so a
// scan is cheaper than keeping a second tree.
func candidateNameTaken(e *election, name string) bool {
	taken := false
	e.candidates.Iterate("", "", func(_ string, v any) bool {
		if v.(*candidate).name == name {
			taken = true
			return true
		}
		return false
	})
	return taken
}

// AttestRoll lets a candidate state publicly that they have checked the
// frozen roll. The hash given must equal the stored hash. Allowed from
// NominationStart until VotingStart.
func AttestRoll(cur realm, orgSlug, electionID, rollHash string) {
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
	v := e.candidates.Get(caller.String())
	if v == nil {
		panic(ErrNotCandidate)
	}
	ph := phaseOf(e, now)
	if ph != el.PhaseNomination && ph != el.PhaseGap {
		panic(ErrAttestClosed)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	if rollHash != e.rollHash {
		panic(ErrRollHashMismatch)
	}
	c := v.(*candidate)
	if c.attested {
		panic(ErrAlreadyAttested)
	}
	c.attested = true
	c.attestedAt = now
	chain.Emit("RollAttested", "org", orgSlug, "election", electionID, "candidate", caller.String(), "rollHash", rollHash)
}

func assertNotCancelled(e *election) {
	if e.cancelled {
		panic(ErrCancelled)
	}
}
