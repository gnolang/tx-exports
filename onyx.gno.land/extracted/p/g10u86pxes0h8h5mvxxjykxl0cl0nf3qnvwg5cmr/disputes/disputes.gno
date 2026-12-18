// Package disputes is a disagreement with one adjudicator, a deadline, and an outcome for a timeout
// nobody decided.
//
// The `undecided` outcome is the whole reason this is a library rather than a convention. A timeout
// that silently becomes "rejected" is a decision nobody made, and a system that cannot tell the two
// apart will eventually attribute the decision to whoever is convenient.
package disputes

import "strconv"

const (
	// Open means the adjudicator may still resolve it.
	Open = "open"
	// Resolved means the adjudicator decided, inside the deadline.
	Resolved = "resolved"
	// Undecided means the deadline passed and nobody decided. It is an outcome, not a failure.
	Undecided = "undecided"
	// Upheld means the adjudicator agreed with the opener.
	Upheld = "upheld"
	// Dismissed means the adjudicator did not.
	Dismissed = "dismissed"
)

// Dispute is one disagreement.
type Dispute struct {
	Claim        string
	Opener       address
	Adjudicator  address
	ReasonDigest string
	Deadline     int64
	Outcome      string
	ClosedBy     address
	ResolvedAt   int64
}

// New records a dispute. It needs one adjudicator by name — a dispute whose adjudicator is "whoever
// calls next" is not a dispute, it is a race — and a deadline, so the undecided path always exists.
func New(claim string, opener, adjudicator address, reasonDigest string, deadline int64) Dispute {
	if claim == "" {
		panic("a dispute needs a claim")
	}
	if reasonDigest == "" {
		panic("a dispute needs the digest of the reason it was opened")
	}
	if adjudicator == address("") {
		panic("a dispute needs one adjudicator")
	}
	if deadline <= 0 {
		panic("a dispute needs a deadline height above zero")
	}
	return Dispute{Claim: claim, Opener: opener, Adjudicator: adjudicator,
		ReasonDigest: reasonDigest, Deadline: deadline}
}

// State answers with Open, Resolved or Undecided.
func (d Dispute) State() string {
	if d.Outcome == "" {
		return Open
	}
	if d.Outcome == Undecided {
		return Undecided
	}
	return Resolved
}

// Resolve records the adjudicator's decision, refusing anybody else, any other outcome, and any
// height past the deadline.
func (d Dispute) Resolve(caller address, outcome string, height int64) Dispute {
	if d.Outcome != "" {
		panic("dispute is already resolved")
	}
	if caller != d.Adjudicator {
		panic("caller is not the adjudicator")
	}
	if outcome != Upheld && outcome != Dismissed {
		panic("an outcome is upheld or dismissed, not " + outcome)
	}
	if height > d.Deadline {
		panic("adjudicator is out of time: deadline passed at height " +
			strconv.FormatInt(d.Deadline, 10))
	}
	d.Outcome = outcome
	d.ResolvedAt = height
	d.ClosedBy = caller
	return d
}

// CloseUnresolved closes a dispute the adjudicator let pass, recording who closed it and that nobody
// decided. Anyone may close it; the outcome tells the reader what closing meant.
func (d Dispute) CloseUnresolved(caller address, height int64) Dispute {
	if d.Outcome != "" {
		panic("dispute is already resolved")
	}
	if height <= d.Deadline {
		panic("the deadline has not passed: height " + strconv.FormatInt(height, 10) +
			" is not after " + strconv.FormatInt(d.Deadline, 10))
	}
	d.Outcome = Undecided
	d.ResolvedAt = height
	d.ClosedBy = caller
	return d
}
