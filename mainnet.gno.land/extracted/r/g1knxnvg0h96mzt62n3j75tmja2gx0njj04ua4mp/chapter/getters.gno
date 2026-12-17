package chapter

import "time"

// Importable read functions. They take no `cur`, so other realms can call
// them directly. Every value returned is a copy; no pointer to internal
// state ever leaves the realm.

// OfficeHolder returns the holder of the latest certified term for an
// office, and false when the office has no holder yet.
func OfficeHolder(orgSlug, officeSlug string) (address, bool) {
	o, ok := getOrg(orgSlug)
	if !ok {
		return "", false
	}
	v := o.offices.Get(officeSlug)
	if v == nil {
		return "", false
	}
	terms := v.(*office).terms
	if len(terms) == 0 {
		return "", false
	}
	return terms[len(terms)-1].holder, true
}

// IsOnRoll reports whether addr is on the roll of an election.
func IsOnRoll(orgSlug, electionID string, addr address) bool {
	e, ok := getElection(orgSlug, electionID)
	if !ok {
		return false
	}
	return e.roll.Has(addr.String())
}

// RollHash returns the frozen roll hash, or the hash the roll is fixed to
// once nomination has started. Empty before nomination or if not found.
func RollHash(orgSlug, electionID string) string {
	e, ok := getElection(orgSlug, electionID)
	if !ok {
		return ""
	}
	return currentRollHash(e, time.Now().Unix())
}

// ResultView is a plain value copy of an election's state and result.
type ResultView struct {
	Found       bool
	Phase       string
	Certified   bool
	Status      string // Elected, Tied or Void once certified, else ""
	Winner      address
	Tied        []address
	Reason      string
	Committed   int
	Revealed    int
	CertifiedAt int64
	RollHash    string
}

// ElectionResult returns a value copy of an election's result. Found is
// false when the election does not exist.
func ElectionResult(orgSlug, electionID string) ResultView {
	e, ok := getElection(orgSlug, electionID)
	if !ok {
		return ResultView{}
	}
	now := time.Now().Unix()
	v := ResultView{
		Found:     true,
		Phase:     phaseOf(e, now).String(),
		Certified: e.certified,
		Committed: e.sealed,
		Revealed:  e.opened,
		RollHash:  currentRollHash(e, now),
	}
	if e.certified {
		r := e.result
		v.Status = r.status.String()
		v.Winner = r.winner
		v.Reason = r.reason
		v.Committed = r.committed
		v.Revealed = r.revealed
		v.CertifiedAt = r.certifiedAt
		v.Tied = make([]address, len(r.tied))
		copy(v.Tied, r.tied)
	}
	return v
}
