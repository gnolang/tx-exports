package chapter

import (
	"chain"
	"strconv"
	"strings"
	"time"

	el "gno.land/p/g1knxnvg0h96mzt62n3j75tmja2gx0njj04ua4mp/electionlogic"
)

// MaxAddressesPerCall bounds the gas of one AddVoters call.
const MaxAddressesPerCall = 100

// CreateElection opens a single-seat election for an office. Only the
// organisation's officer can call it. The five times are unix seconds and
// can never change afterwards: there is no function that edits them.
// Returns the election ID ("1", "2", ...).
func CreateElection(cur realm, orgSlug, officeSlug string, nomStart, nomEnd, voteStart, voteEnd, revealEnd int64, quorum int) string {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	o := mustOrg(orgSlug)
	if caller != o.founder {
		panic(ErrNotOfficer)
	}
	if err := el.ValidateSlug(officeSlug); err != nil {
		panic("office: " + err.Error())
	}
	now := time.Now().Unix()
	tt := el.Timetable{
		NominationStart: nomStart,
		NominationEnd:   nomEnd,
		VotingStart:     voteStart,
		VotingEnd:       voteEnd,
		RevealEnd:       revealEnd,
	}
	if err := el.ValidateTimetable(tt, now); err != nil {
		panic(err.Error())
	}
	if quorum < 1 || quorum > 100000 {
		panic(ErrQuorum)
	}

	n := o.nextID.Next()
	id := strconv.FormatUint(uint64(n), 10)
	o.elections.Set(n.String(), &election{
		id:        id,
		orgSlug:   orgSlug,
		office:    officeSlug,
		officer:   caller,
		tt:        tt,
		quorum:    quorum,
		createdAt: now,
	})
	if !o.offices.Has(officeSlug) {
		o.offices.Set(officeSlug, &office{name: officeSlug})
	}
	chain.Emit("ElectionCreated", "org", orgSlug, "election", id, "office", officeSlug)
	return id
}

// AddVoters adds a comma-separated list of addresses to the roll. Officer
// only, Draft phase only. Spaces around addresses are ignored.
func AddVoters(cur realm, orgSlug, electionID, addresses string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	e := mustElection(orgSlug, electionID)
	assertEditableRoll(e, caller)

	parts := strings.Split(addresses, ",")
	if len(parts) > MaxAddressesPerCall {
		panic(ErrTooManyAddresses)
	}
	// Validate the whole batch before writing anything. A panic reverts the
	// transaction anyway; checking first also keeps the code easy to reason
	// about and makes the all-or-nothing rule visible in tests.
	var batch []address
	seen := map[string]bool{}
	for _, p := range parts {
		s := strings.TrimSpace(p)
		if s == "" {
			continue
		}
		a := address(s)
		checkNewVoter(e, a)
		if seen[s] {
			panic(ErrAlreadyOnRoll)
		}
		seen[s] = true
		batch = append(batch, a)
	}
	if len(batch) == 0 {
		panic(ErrNoAddresses)
	}
	for _, a := range batch {
		e.roll.Set(a.String(), &ballot{})
	}
	added := len(batch)
	chain.Emit("VotersAdded", "org", orgSlug, "election", electionID, "count", strconv.Itoa(added), "size", strconv.Itoa(e.roll.Size()))
}

// RemoveVoter removes one address from the roll. Officer only, Draft only.
func RemoveVoter(cur realm, orgSlug, electionID string, addr address) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	e := mustElection(orgSlug, electionID)
	assertEditableRoll(e, caller)
	if _, removed := e.roll.Remove(addr.String()); !removed {
		panic(ErrNotOnRoll)
	}
	chain.Emit("VoterRemoved", "org", orgSlug, "election", electionID, "voter", addr.String())
}

// FreezeRoll stores the roll hash. Anyone may call it at or after
// NominationStart. Other actions freeze the roll on their own, so this only
// matters when nobody has acted yet.
func FreezeRoll(cur realm, orgSlug, electionID string) string {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	e := mustElection(orgSlug, electionID)
	if e.cancelled {
		panic(ErrCancelled)
	}
	now := time.Now().Unix()
	if now < e.tt.NominationStart {
		panic(ErrFreezeTooEarly)
	}
	if freezeRoll(e, now) {
		emitFrozen(e)
	}
	return e.rollHash
}

// Cancel stops an election before voting opens. Officer only. The reason is
// public and cannot be changed.
func Cancel(cur realm, orgSlug, electionID, reason string) {
	if !cur.IsCurrent() {
		panic(ErrNotCurrent)
	}
	caller := cur.Previous().Address()

	e := mustElection(orgSlug, electionID)
	if caller != e.officer {
		panic(ErrNotOfficer)
	}
	if e.cancelled {
		panic(ErrCancelled)
	}
	now := time.Now().Unix()
	if now >= e.tt.VotingStart {
		panic(ErrCancelTooLate)
	}
	if err := el.ValidateText(reason, el.MaxReasonLen); err != nil {
		panic("reason: " + err.Error())
	}
	e.cancelled = true
	e.cancelReason = reason
	e.cancelledAt = now
	chain.Emit("ElectionCancelled", "org", orgSlug, "election", electionID)
}

func assertEditableRoll(e *election, caller address) {
	if caller != e.officer {
		panic(ErrNotOfficer)
	}
	if e.cancelled {
		panic(ErrCancelled)
	}
	if phaseOf(e, time.Now().Unix()) != el.PhaseDraft {
		panic(ErrRollLocked)
	}
}

func checkNewVoter(e *election, a address) {
	if !a.IsValid() {
		panic(ErrBadAddress)
	}
	if a == e.officer {
		panic(ErrOfficerOnRoll)
	}
	if e.roll.Has(a.String()) {
		panic(ErrAlreadyOnRoll)
	}
}

func emitFrozen(e *election) {
	chain.Emit("RollFrozen", "org", e.orgSlug, "election", e.id, "rollHash", e.rollHash, "size", strconv.Itoa(e.roll.Size()))
}
