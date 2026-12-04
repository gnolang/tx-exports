package crucible

import "strconv"

// PropertyResult captures the outcome of a single property-based fuzz campaign,
// including the original failing witness, shrunk minimal counterexample, panic
// message (if any), and shrink steps performed.
type PropertyResult struct {
	Name            string
	Seed            uint64
	Runs            int
	Passed          bool
	FailedAtRun     int
	OriginalWitness string
	ShrunkWitness   string
	ShrinkSteps     int
	Reason          string
}

// safeEval executes fn inside a recover() boundary so panics inside a realm
// under test are captured as structured property failures rather than crashing
// the fuzzer before shrinking can run.
func safeEval(fn func() (bool, string)) (ok bool, reason string) {
	defer func() {
		if r := recover(); r != nil {
			ok = false
			reason = "panic: " + panicToString(r)
		}
	}()
	return fn()
}

func panicToString(r any) string {
	switch v := r.(type) {
	case string:
		return v
	case error:
		return v.Error()
	case int:
		return strconv.Itoa(v)
	case int64:
		return strconv.FormatInt(v, 10)
	default:
		return "unknown panic"
	}
}

// ForAllInt64 runs a property check across `runs` deterministic int64 inputs in [min, max].
// If a counterexample is found, Crucible automatically binary-shrinks it toward 0 (or min)
// to report the smallest failing value.
func ForAllInt64(name string, seed uint64, runs int, min, max int64, prop func(v int64) (bool, string)) PropertyResult {
	if runs <= 0 {
		runs = 100
	}
	rng := NewRNG(seed)
	for i := 1; i <= runs; i++ {
		val := rng.Int64Range(min, max)
		ok, reason := safeEval(func() (bool, string) {
			return prop(val)
		})
		if !ok {
			shrunk, steps, shrunkReason := ShrinkInt64(val, min, max, prop)
			if shrunkReason == "" {
				shrunkReason = reason
			}
			return PropertyResult{
				Name:            name,
				Seed:            seed,
				Runs:            i,
				Passed:          false,
				FailedAtRun:     i,
				OriginalWitness: FormatInt64(val),
				ShrunkWitness:   FormatInt64(shrunk),
				ShrinkSteps:     steps,
				Reason:          shrunkReason,
			}
		}
	}
	return PropertyResult{
		Name:   name,
		Seed:   seed,
		Runs:   runs,
		Passed: true,
	}
}

// ShrinkInt64 reduces a failing int64 witness toward zero (or the nearest bound)
// using exact binary search between the passing target and failing witness.
func ShrinkInt64(failing, min, max int64, prop func(v int64) (bool, string)) (int64, int, string) {
	best := failing
	bestReason := ""
	steps := 0

	// Target is 0 if inside [min, max], otherwise the bound closest to 0.
	target := int64(0)
	if target < min {
		target = min
	} else if target > max {
		target = max
	}

	if best == target {
		return best, 0, bestReason
	}

	// If target itself fails, we are already at the minimal value.
	ok, reason := safeEval(func() (bool, string) { return prop(target) })
	steps++
	if !ok {
		return target, steps, reason
	}

	// Binary search invariant: lo passes, hi (best) fails.
	lo := target
	hi := best
	for i := 0; i < 64; i++ {
		if absDiff(hi, lo) <= 1 {
			break
		}
		mid := lo + (hi-lo)/2
		if mid == lo || mid == hi {
			break
		}
		mOK, mReason := safeEval(func() (bool, string) { return prop(mid) })
		steps++
		if !mOK {
			hi = mid
			best = mid
			bestReason = mReason
		} else {
			lo = mid
		}
	}
	return best, steps, bestReason
}

func closerToTarget(a, b, target int64) bool {
	da := absDiff(a, target)
	db := absDiff(b, target)
	return da < db
}

func absDiff(a, b int64) uint64 {
	if a >= b {
		return uint64(a - b)
	}
	return uint64(b - a)
}

// ForAllPairInt64 fuzzes pairs (a, b) in [min, max] and shrinks both components
// independently upon discovering a failure.
func ForAllPairInt64(name string, seed uint64, runs int, min, max int64, prop func(a, b int64) (bool, string)) PropertyResult {
	if runs <= 0 {
		runs = 100
	}
	rng := NewRNG(seed)
	for i := 1; i <= runs; i++ {
		a := rng.Int64Range(min, max)
		b := rng.Int64Range(min, max)
		ok, reason := safeEval(func() (bool, string) {
			return prop(a, b)
		})
		if !ok {
			sa, stepsA, rA := ShrinkInt64(a, min, max, func(x int64) (bool, string) {
				return prop(x, b)
			})
			sb, stepsB, rB := ShrinkInt64(b, min, max, func(y int64) (bool, string) {
				return prop(sa, y)
			})
			finalReason := reason
			if rB != "" {
				finalReason = rB
			} else if rA != "" {
				finalReason = rA
			}
			return PropertyResult{
				Name:            name,
				Seed:            seed,
				Runs:            i,
				Passed:          false,
				FailedAtRun:     i,
				OriginalWitness: "(" + FormatInt64(a) + ", " + FormatInt64(b) + ")",
				ShrunkWitness:   "(" + FormatInt64(sa) + ", " + FormatInt64(sb) + ")",
				ShrinkSteps:     stepsA + stepsB,
				Reason:          finalReason,
			}
		}
	}
	return PropertyResult{
		Name:   name,
		Seed:   seed,
		Runs:   runs,
		Passed: true,
	}
}

// ForAllString fuzzes ASCII strings and delta-shrinks failing strings by removing
// slices/characters until a minimal failing string remains.
func ForAllString(name string, seed uint64, runs, minLen, maxLen int, prop func(s string) (bool, string)) PropertyResult {
	if runs <= 0 {
		runs = 100
	}
	rng := NewRNG(seed)
	for i := 1; i <= runs; i++ {
		s := rng.ASCIIString(minLen, maxLen)
		ok, reason := safeEval(func() (bool, string) {
			return prop(s)
		})
		if !ok {
			shrunk, steps, shrunkReason := ShrinkString(s, minLen, prop)
			if shrunkReason == "" {
				shrunkReason = reason
			}
			return PropertyResult{
				Name:            name,
				Seed:            seed,
				Runs:            i,
				Passed:          false,
				FailedAtRun:     i,
				OriginalWitness: s,
				ShrunkWitness:   shrunk,
				ShrinkSteps:     steps,
				Reason:          shrunkReason,
			}
		}
	}
	return PropertyResult{
		Name:   name,
		Seed:   seed,
		Runs:   runs,
		Passed: true,
	}
}

// ShrinkString performs delta-debugging deletion on a failing string down to minLen.
func ShrinkString(failing string, minLen int, prop func(s string) (bool, string)) (string, int, string) {
	best := failing
	bestReason := ""
	steps := 0

	// Try empty / minLen prefix first.
	if len(best) > minLen {
		cand := best[:minLen]
		ok, reason := safeEval(func() (bool, string) { return prop(cand) })
		if !ok {
			return cand, 1, reason
		}
	}

	// Chunk removal loop (ddmin-inspired).
	chunk := len(best) / 2
	for chunk >= 1 && len(best) > minLen {
		improved := false
		for i := 0; i < len(best); i += chunk {
			end := i + chunk
			if end > len(best) {
				end = len(best)
			}
			cand := best[:i] + best[end:]
			if len(cand) < minLen {
				continue
			}
			ok, reason := safeEval(func() (bool, string) { return prop(cand) })
			if !ok {
				best = cand
				bestReason = reason
				steps++
				improved = true
				break
			}
		}
		if !improved {
			chunk /= 2
		}
	}
	return best, steps, bestReason
}
