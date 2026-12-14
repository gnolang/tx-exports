package g1ekasq5kwales2t3re9sref0l2uv32v602ec037

// Decision is the single source of truth for what a proposal's state is and
// what the reader is told about it. Merge() calls decide() with transaction
// state; the renderer calls decide() with the same state. Both get the same
// answer, so the page cannot claim an outcome the code would refuse.
type Decision struct {
	Verdict    string
	Code       string
	Approved   int
	Required   int
	Shortfall  int
	Remaining  []string
	BaseRev    int
	CurrentRev int
}

func decide(p Proposal, head Revision) Decision {
	d := Decision{
		Approved:   len(p.Votes),
		Required:   doc.Threshold,
		BaseRev:    p.BaseRev,
		CurrentRev: head.Number,
	}

	// A closed proposal reports the verdict saved when it closed. The renderer
	// never re-derives closure from a low vote count.
	if p.State != StateOpen {
		d.Verdict = VerdictRejected
		if p.Reason != "" {
			d.Code = p.Reason
		} else {
			d.Code = StateMerged
		}
		return d
	}

	// Base no longer current: no number of approvals can merge this.
	if p.BaseRev != head.Number {
		d.Verdict = VerdictRejected
		d.Code = ReasonBaseSuperseded
		return d
	}

	// Base current but not enough approvals: blocked, voting stays open.
	if d.Approved < d.Required {
		d.Verdict = VerdictBlocked
		d.Code = ReasonNoApprovals
		d.Shortfall = d.Required - d.Approved
		d.Remaining = pendingNames(p)
		return d
	}

	d.Verdict = VerdictReady
	return d
}
