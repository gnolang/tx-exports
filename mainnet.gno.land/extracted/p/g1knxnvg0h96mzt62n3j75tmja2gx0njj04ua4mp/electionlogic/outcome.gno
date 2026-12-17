package electionlogic

// Status is the certified outcome of an election.
type Status int

const (
	StatusVoid Status = iota
	StatusElected
	StatusTied
)

func (s Status) String() string {
	switch s {
	case StatusElected:
		return "Elected"
	case StatusTied:
		return "Tied"
	}
	return "Void"
}

// Void reasons, shown on the election page.
const (
	ReasonNoCandidates = "no candidates"
	ReasonNoReveals    = "no revealed ballots"
	ReasonQuorumNotMet = "quorum not met"
)

// Tally is the revealed vote count for one candidate.
type Tally struct {
	Candidate string
	Votes     int
}

// Outcome is the result of PickOutcome. Tied lists every candidate that
// shares the maximum, in the order the tallies were given.
type Outcome struct {
	Status Status
	Winner string
	Tied   []string
	Top    int
	Reason string
}

// PickOutcome decides the result from revealed tallies. There is no random
// tiebreak: a tie is reported as a tie.
func PickOutcome(tallies []Tally, revealed int, quorum int) Outcome {
	if len(tallies) == 0 {
		return Outcome{Status: StatusVoid, Reason: ReasonNoCandidates}
	}
	if revealed <= 0 {
		return Outcome{Status: StatusVoid, Reason: ReasonNoReveals}
	}
	if revealed < quorum {
		return Outcome{Status: StatusVoid, Reason: ReasonQuorumNotMet}
	}
	top := 0
	for _, t := range tallies {
		if t.Votes > top {
			top = t.Votes
		}
	}
	var leaders []string
	for _, t := range tallies {
		if t.Votes == top {
			leaders = append(leaders, t.Candidate)
		}
	}
	if len(leaders) == 1 {
		return Outcome{Status: StatusElected, Winner: leaders[0], Top: top}
	}
	return Outcome{Status: StatusTied, Tied: leaders, Top: top}
}
