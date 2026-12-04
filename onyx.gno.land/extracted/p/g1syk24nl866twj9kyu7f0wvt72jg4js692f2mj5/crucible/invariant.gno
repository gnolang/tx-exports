package crucible

import (
	"strconv"
	"strings"
)

// ActionOp represents a single concrete action invocation in a stateful fuzz trace.
// Recording concrete integer parameters alongside the action name allows Crucible
// to replay AND delta-shrink failing multi-step call sequences deterministically.
type ActionOp struct {
	ActionIdx int
	Name      string
	ActorIdx  int
	Arg1      int64
	Arg2      int64
}

// Format returns a compact, human-readable trace line for an ActionOp.
func (op ActionOp) Format() string {
	return op.Name + "(actor=" + strconv.Itoa(op.ActorIdx) +
		", arg1=" + strconv.FormatInt(op.Arg1, 10) +
		", arg2=" + strconv.FormatInt(op.Arg2, 10) + ")"
}

// FormatTrace renders a slice of ActionOps as a numbered exploit sequence.
func FormatTrace(ops []ActionOp) string {
	if len(ops) == 0 {
		return "<empty>"
	}
	var b strings.Builder
	for i, op := range ops {
		if i > 0 {
			b.WriteString(" -> ")
		}
		b.WriteString(strconv.Itoa(i + 1))
		b.WriteString(".")
		b.WriteString(op.Format())
	}
	return b.String()
}

// ActionSpec defines one stateful transition that Crucible can schedule during
// a stateful invariant fuzz campaign.
type ActionSpec struct {
	Name string
	// Gen builds a deterministic ActionOp from the fuzzer's RNG.
	Gen func(r *RNG) ActionOp
	// Apply executes the op against the system under test.
	// Returning a non-empty string flags an unexpected execution error;
	// panics are caught automatically unless AllowPanic is true.
	Apply func(op ActionOp) string
	// AllowPanic marks expected revert/panic guards (e.g., "insufficient funds")
	// so the fuzzer checks invariants even when invalid actions revert cleanly.
	AllowPanic bool
}

// InvariantSpec defines a global safety property verified after EVERY step.
type InvariantSpec struct {
	Name  string
	Check func() (bool, string)
}

// CampaignConfig configures a stateful invariant campaign.
type CampaignConfig struct {
	SuiteName    string
	Seed         uint64
	Sequences    int // number of independent randomized sequences to run
	MaxSteps     int // max actions per sequence
	Reset        func()
	Actions      []ActionSpec
	Invariants   []InvariantSpec
}

// CampaignResult reports the full outcome of a stateful invariant campaign,
// including both the original failing trace and the delta-shrunk minimal trace.
type CampaignResult struct {
	SuiteName        string
	Seed             uint64
	SequencesRun     int
	TotalStepsRun    int
	InvariantsCount  int
	Passed           bool
	ViolatedName     string
	Reason           string
	OriginalTrace    []ActionOp
	ShrunkTrace      []ActionOp
	ShrinkAttempts   int
	Digest           string
}

// RunCampaign executes randomized multi-step action sequences against the realm
// under test, checking every invariant after every step. If any invariant fails
// (or an unexpected panic occurs), Crucible automatically replays and delta-shrinks
// the failing sequence to the smallest reproducible exploit trace.
func RunCampaign(cfg CampaignConfig) CampaignResult {
	if cfg.Sequences <= 0 {
		cfg.Sequences = 50
	}
	if cfg.MaxSteps <= 0 {
		cfg.MaxSteps = 20
	}
	if len(cfg.Actions) == 0 {
		panic("crucible: RunCampaign requires at least one ActionSpec")
	}

	rng := NewRNG(cfg.Seed)
	totalSteps := 0

	for seq := 1; seq <= cfg.Sequences; seq++ {
		if cfg.Reset != nil {
			cfg.Reset()
		}
		steps := 1 + rng.Intn(cfg.MaxSteps)
		trace := make([]ActionOp, 0, steps)

		for s := 0; s < steps; s++ {
			actIdx := rng.Intn(len(cfg.Actions))
			spec := cfg.Actions[actIdx]
			op := spec.Gen(rng)
			op.ActionIdx = actIdx
			op.Name = spec.Name
			trace = append(trace, op)
			totalSteps++

			violated, invName, reason := executeStepAndCheck(spec, op, cfg.Invariants)
			if violated {
				shrunk, attempts, finalInv, finalReason := shrinkSequence(cfg, trace)
				if finalInv == "" {
					finalInv = invName
				}
				if finalReason == "" {
					finalReason = reason
				}
				res := CampaignResult{
					SuiteName:       cfg.SuiteName,
					Seed:            cfg.Seed,
					SequencesRun:    seq,
					TotalStepsRun:   totalSteps,
					InvariantsCount: len(cfg.Invariants),
					Passed:          false,
					ViolatedName:    finalInv,
					Reason:          finalReason,
					OriginalTrace:   trace,
					ShrunkTrace:     shrunk,
					ShrinkAttempts:  attempts,
				}
				res.Digest = ComputeReportDigest(
					cfg.SuiteName,
					cfg.Seed,
					res.SequencesRun,
					len(cfg.Actions),
					len(cfg.Invariants),
					false,
					FormatTrace(res.ShrunkTrace),
				)
				return res
			}
		}
	}

	res := CampaignResult{
		SuiteName:       cfg.SuiteName,
		Seed:            cfg.Seed,
		SequencesRun:    cfg.Sequences,
		TotalStepsRun:   totalSteps,
		InvariantsCount: len(cfg.Invariants),
		Passed:          true,
	}
	res.Digest = ComputeReportDigest(
		cfg.SuiteName,
		cfg.Seed,
		res.SequencesRun,
		len(cfg.Actions),
		len(cfg.Invariants),
		true,
		"",
	)
	return res
}

func executeStepAndCheck(spec ActionSpec, op ActionOp, invariants []InvariantSpec) (bool, string, string) {
	ok, errMsg := safeEval(func() (bool, string) {
		msg := spec.Apply(op)
		if msg != "" {
			return false, msg
		}
		return true, ""
	})
	if !ok {
		if strings.HasPrefix(errMsg, "panic: ") && spec.AllowPanic {
			// Expected guard panic; still verify all invariants remain intact.
		} else {
			return true, "action:" + spec.Name, errMsg
		}
	}
	for _, inv := range invariants {
		invOK, invReason := safeEval(func() (bool, string) {
			return inv.Check()
		})
		if !invOK {
			return true, inv.Name, invReason
		}
	}
	return false, "", ""
}

// replayTrace resets state and runs ops sequentially, returning true if the
// trace still triggers a failure.
func replayTrace(cfg CampaignConfig, ops []ActionOp) (bool, string, string) {
	if cfg.Reset != nil {
		cfg.Reset()
	}
	for _, op := range ops {
		if op.ActionIdx < 0 || op.ActionIdx >= len(cfg.Actions) {
			continue
		}
		spec := cfg.Actions[op.ActionIdx]
		violated, invName, reason := executeStepAndCheck(spec, op, cfg.Invariants)
		if violated {
			return true, invName, reason
		}
	}
	return false, "", ""
}

// shrinkSequence applies delta-debugging removal of actions plus argument
// minimization so a 25-step random fuzz failure shrinks to a 1-3 step PoC.
func shrinkSequence(cfg CampaignConfig, failing []ActionOp) ([]ActionOp, int, string, string) {
	best := make([]ActionOp, len(failing))
	copy(best, failing)
	attempts := 0
	bestInv := ""
	bestReason := ""

	// Phase 1: ddmin chunk deletion.
	chunk := len(best) / 2
	if chunk == 0 && len(best) > 1 {
		chunk = 1
	}
	for chunk >= 1 && len(best) > 1 {
		improved := false
		for i := 0; i < len(best); i += chunk {
			end := i + chunk
			if end > len(best) {
				end = len(best)
			}
			cand := make([]ActionOp, 0, len(best)-(end-i))
			cand = append(cand, best[:i]...)
			cand = append(cand, best[end:]...)
			if len(cand) == 0 {
				continue
			}
			attempts++
			if failed, invName, reason := replayTrace(cfg, cand); failed {
				best = cand
				bestInv = invName
				bestReason = reason
				improved = true
				break
			}
		}
		if !improved {
			chunk /= 2
		}
	}

	// Phase 2: single-element deletion pass to guarantee 1-minimality.
	changed := true
	for changed && len(best) > 1 {
		changed = false
		for i := 0; i < len(best); i++ {
			cand := make([]ActionOp, 0, len(best)-1)
			cand = append(cand, best[:i]...)
			cand = append(cand, best[i+1:]...)
			attempts++
			if failed, invName, reason := replayTrace(cfg, cand); failed {
				best = cand
				bestInv = invName
				bestReason = reason
				changed = true
				break
			}
		}
	}

	// Phase 3: binary-shrink Arg1 and Arg2 toward 0 on each remaining step.
	for i := range best {
		if best[i].Arg1 != 0 {
			orig := best[i].Arg1
			lo, hi := int64(0), orig
			cand0 := make([]ActionOp, len(best))
			copy(cand0, best)
			cand0[i].Arg1 = 0
			attempts++
			if failed, invName, reason := replayTrace(cfg, cand0); failed {
				best = cand0
				bestInv = invName
				bestReason = reason
			} else {
				for iter := 0; iter < 32 && absDiff(hi, lo) > 1; iter++ {
					mid := lo + (hi-lo)/2
					if mid == lo || mid == hi {
						break
					}
					cand := make([]ActionOp, len(best))
					copy(cand, best)
					cand[i].Arg1 = mid
					attempts++
					if failed, invName, reason := replayTrace(cfg, cand); failed {
						hi = mid
						best = cand
						bestInv = invName
						bestReason = reason
					} else {
						lo = mid
					}
				}
			}
		}
	}

	return best, attempts, bestInv, bestReason
}
