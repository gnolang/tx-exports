package hireling

// Outcome is the result of a council tally.
type Outcome int

const (
	Undecided Outcome = iota
	Guilty
	NotGuilty
)

// Tally implements PRD 9.5. D = eligible - abstain. The verdict is Guilty when
// yes >= MinVotes and 2*yes > D, NotGuilty when no >= MinVotes and 2*no > D,
// otherwise Undecided. Both cannot hold at once, because yes + no <= D.
//
// eligible must be the electorate snapshotted at OpenDispute (PRD 9.5), and
// yes, no and abstain must count only votes cast by that snapshot. The realm
// must never pass a live council count: Tally panics on a negative input or
// when yes + no + abstain > eligible, which is how a mismatch shows up.
func Tally(eligible, yes, no, abstain int) Outcome {
	if eligible < 0 || yes < 0 || no < 0 || abstain < 0 {
		panic("hireling: negative vote count")
	}
	if yes > eligible || no > eligible-yes || abstain > eligible-yes-no {
		panic("hireling: more votes than eligible jurors")
	}
	d := eligible - abstain
	if yes >= MinVotes && 2*yes > d {
		return Guilty
	}
	if no >= MinVotes && 2*no > d {
		return NotGuilty
	}
	return Undecided
}
