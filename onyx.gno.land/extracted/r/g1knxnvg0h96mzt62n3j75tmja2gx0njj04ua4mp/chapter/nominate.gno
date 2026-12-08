package chapter

import (
	"chain"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// Nominate puts the caller forward as a candidate. The caller must be on the
// roll, the election must be in Nomination, and each voter can stand once.
func Nominate(cur realm, orgSlug, electionID, statement string) {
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
	if !e.roll.Has(caller.String()) {
		panic(ErrNotOnRoll)
	}
	if phaseOf(e, now) != el.PhaseNomination {
		panic(ErrNominationClosed)
	}
	if e.candidates.Has(caller.String()) {
		panic(ErrAlreadyNominated)
	}
	if err := el.ValidateText(statement, el.MaxStatementLen); err != nil {
		panic("statement: " + err.Error())
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	e.candidates.Set(caller.String(), &candidate{
		addr:        caller,
		statement:   statement,
		nominatedAt: now,
	})
	e.counts.Set(caller.String(), 0)
	chain.Emit("Nominated", "org", orgSlug, "election", electionID, "candidate", caller.String())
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
