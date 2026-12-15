package gtight

// Shadow model (guard v2). A candidate model is scored on every decision
// next to the live one and stored in the receipt, but it never acts: the
// final verdict is exactly what Gate gives without it. Its track record
// (ShadowTally) is the evidence for a later, timelocked switch.
//
// A shadow that panics is recorded as Failed and the payment goes on. A
// shadow that runs out of gas cannot be recovered from in Gno, so a realm
// should only shadow models whose eval gas it has measured.

// ShadowRun is what a receipt stores about the shadow on one decision.
type ShadowRun struct {
	Ran     bool  // a shadow model was attached
	Failed  bool  // it panicked
	Scores  []int // its scores
	Verdict int   // its own verdict (policy on its scores; malformed = REVIEW)
	Would   int   // the final verdict had it been live: Tighten(rule, Verdict)
}

// GateShadow is Gate for the live model plus a shadow run on the same
// features. The shadow runs on every decision, BLOCK rules included, so its
// record covers all traffic.
func GateShadow(rule int, live, shadow Model, feat string, p Policy) (scores []int, modelV, final int, sh ShadowRun) {
	scores, modelV, final = Gate(rule, live, feat, p)
	scores = append([]int(nil), scores...) // a shadow may reuse the live model's slice
	if shadow == nil {
		return
	}
	sh = runShadow(rule, shadow, feat, p)
	return
}

func runShadow(rule int, m Model, feat string, p Policy) (sh ShadowRun) {
	sh.Ran = true
	done := false
	defer func() {
		// a flag, not recover() != nil: panic(nil) must count as a failure too
		recover()
		if !done {
			sh = ShadowRun{Ran: true, Failed: true, Verdict: NotRun, Would: NotRun}
		}
	}()
	s := m(feat)
	sh.Scores = append([]int(nil), s...)
	if len(s) != 3 {
		sh.Verdict = Review
	} else {
		if p == nil {
			p = Decide
		}
		sh.Verdict = p(s, feat)
	}
	sh.Would = Tighten(rule, sh.Verdict)
	done = true
	return
}

// ShadowTally is a shadow's record against the live final verdicts.
type ShadowTally struct {
	N        int64 // decisions with a shadow attached
	Agree    int64 // Would == final
	Stricter int64 // Would > final: the shadow would have held or blocked more
	Looser   int64 // Would < final: the shadow would have let more through
	Failed   int64 // the shadow panicked
}

// Add records one decision.
func (t *ShadowTally) Add(final int, sh ShadowRun) {
	if !sh.Ran {
		return
	}
	t.N++
	switch {
	case sh.Failed:
		t.Failed++
	case sh.Would == final:
		t.Agree++
	case sh.Would > final:
		t.Stricter++
	default:
		t.Looser++
	}
}
