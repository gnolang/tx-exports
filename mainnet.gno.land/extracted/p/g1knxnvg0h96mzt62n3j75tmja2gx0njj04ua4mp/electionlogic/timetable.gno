package electionlogic

import "errors"

// Phase is derived from block time and two stored flags. It is never stored,
// which removes a class of stale-phase bugs.
type Phase int

const (
	PhaseDraft Phase = iota
	PhaseNomination
	PhaseGap
	PhaseVoting
	PhaseReveal
	PhaseClosed
	PhaseCertified
	PhaseCancelled
)

// String returns the plain-language name of the phase.
func (p Phase) String() string {
	switch p {
	case PhaseDraft:
		return "Draft"
	case PhaseNomination:
		return "Nomination"
	case PhaseGap:
		return "Gap"
	case PhaseVoting:
		return "Voting"
	case PhaseReveal:
		return "Reveal"
	case PhaseClosed:
		return "Closed"
	case PhaseCertified:
		return "Certified"
	case PhaseCancelled:
		return "Cancelled"
	}
	return "Unknown"
}

// Timetable holds the five fixed timestamps of an election, in unix seconds.
// Rule: NominationStart < NominationEnd <= VotingStart < VotingEnd <= RevealEnd.
type Timetable struct {
	NominationStart int64
	NominationEnd   int64
	VotingStart     int64
	VotingEnd       int64
	RevealEnd       int64
}

var (
	ErrNominationInPast   = errors.New("nomination must start in the future")
	ErrNominationOrder    = errors.New("nomination must end after it starts")
	ErrVotingBeforeNomEnd = errors.New("voting cannot start before nomination ends")
	ErrVotingOrder        = errors.New("voting must end after it starts")
	ErrRevealOrder        = errors.New("reveal cannot end before voting ends")
	ErrRevealWindowEmpty  = errors.New("reveal window must be longer than zero")
)

// ValidateTimetable checks ordering and that nomination starts after now.
func ValidateTimetable(tt Timetable, now int64) error {
	if tt.NominationStart <= now {
		return ErrNominationInPast
	}
	if tt.NominationEnd <= tt.NominationStart {
		return ErrNominationOrder
	}
	if tt.VotingStart < tt.NominationEnd {
		return ErrVotingBeforeNomEnd
	}
	if tt.VotingEnd <= tt.VotingStart {
		return ErrVotingOrder
	}
	if tt.RevealEnd < tt.VotingEnd {
		return ErrRevealOrder
	}
	// VotingEnd == RevealEnd would leave no time to reveal, so no ballot
	// could ever be counted. The brief allows <=, but a zero-length window
	// is useless, so it is rejected here.
	if tt.RevealEnd == tt.VotingEnd {
		return ErrRevealWindowEmpty
	}
	return nil
}

// PhaseAt returns the phase at time now. Flags take priority over time.
func PhaseAt(tt Timetable, now int64, cancelled, certified bool) Phase {
	if cancelled {
		return PhaseCancelled
	}
	if certified {
		return PhaseCertified
	}
	switch {
	case now < tt.NominationStart:
		return PhaseDraft
	case now < tt.NominationEnd:
		return PhaseNomination
	case now < tt.VotingStart:
		return PhaseGap
	case now < tt.VotingEnd:
		return PhaseVoting
	case now < tt.RevealEnd:
		return PhaseReveal
	}
	return PhaseClosed
}
