package gtight

// Tighten-only model hook (guard v2). The protocol's own rules (hard limits,
// breaker, hold queue) give a rule verdict; a model may only make it
// stricter: ALLOW -> REVIEW/BLOCK, REVIEW -> BLOCK. Nothing a model or a
// policy returns can permit more than the rules already permit.

// NotRun is the model verdict Gate reports when it did not run a model.
const NotRun = -1

func checkVerdict(v int) {
	if v < Allow || v > Block {
		panic("guard: bad verdict")
	}
}

// Tighten returns the stricter of two verdicts.
func Tighten(rule, model int) int {
	checkVerdict(rule)
	checkVerdict(model)
	if model > rule {
		return model
	}
	return rule
}

// Policy turns scores and features into a verdict. nil means Decide.
type Policy func(scores []int, feat string) int

// Gate applies model m to a payment the rules judged rule. It returns the
// scores, the model's verdict and the final verdict.
//   - rule BLOCK, or no model: the model is not run (verdict NotRun).
//   - scores that are not 3 long count as REVIEW (fail closed).
//   - a verdict outside ALLOW..BLOCK from the policy panics, which refuses
//     the whole transaction.
//
// A model that panics also refuses the transaction; callers that would
// rather hold such payments recover around Gate.
func Gate(rule int, m Model, feat string, p Policy) (scores []int, modelV, final int) {
	checkVerdict(rule)
	if rule == Block || m == nil {
		return nil, NotRun, rule
	}
	scores = m(feat)
	if len(scores) != 3 {
		return scores, Review, Tighten(rule, Review)
	}
	if p == nil {
		p = Decide
	}
	modelV = p(scores, feat)
	return scores, modelV, Tighten(rule, modelV)
}
