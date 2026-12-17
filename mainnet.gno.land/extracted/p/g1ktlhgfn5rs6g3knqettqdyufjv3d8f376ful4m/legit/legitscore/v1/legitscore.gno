// Package legitscore turns receipt history into a 0-100 score and risk flags.
// Integer maths only (permille). The score informs lenders: records can be gamed,
// so it must never approve credit automatically.
package legitscore

const (
	neutral  = 600 // permille used when a component has no history
	countCap = 1000000000
)

func clamp(n int) int {
	if n < 0 {
		return 0
	}
	if n > countCap {
		return countCap
	}
	return n
}

// penalty returns n/base in permille, capped. With no base, any n costs the full cap.
func penalty(n, base, limit int) int {
	if n == 0 {
		return 0
	}
	if base == 0 {
		return limit
	}
	p := n * 1000 / base
	if p > limit {
		return limit
	}
	return p
}

// Score weighs clean sales 50%, on-time repayment 30% and reviews 20%, then
// subtracts capped penalties for refunds (20), disputes (10) and self-dealing (20).
func Score(sold, clones, paid, refunds, onTime, late, reviewSum, reviewCount, disputes, selfDealing int) int {
	sold, clones, paid, refunds = clamp(sold), clamp(clones), clamp(paid), clamp(refunds)
	onTime, late, disputes, selfDealing = clamp(onTime), clamp(late), clamp(disputes), clamp(selfDealing)
	reviewSum, reviewCount = clamp(reviewSum), clamp(reviewCount)

	clean, repay, reviews := neutral, neutral, neutral
	if sold+clones > 0 {
		clean = sold * 1000 / (sold + 5*clones)
	}
	if onTime+late > 0 {
		repay = onTime * 1000 / (onTime + late)
	}
	if reviewCount > 0 {
		reviews = reviewSum * 1000 / (5 * reviewCount)
		if reviews > 1000 {
			reviews = 1000
		}
	}
	s := (500*clean + 300*repay + 200*reviews) / 1000
	s -= penalty(refunds, paid, 200) + penalty(disputes, paid, 100) + penalty(selfDealing, paid, 200)
	if s < 0 {
		s = 0
	}
	return s / 10
}

// RefundPercent is refunds/paid as a whole percentage, capped at 100.
func RefundPercent(refunds, paid int) int {
	return penalty(clamp(refunds), clamp(paid), 1000) / 10
}

// RiskFlags lists the risks present, comma separated, or "NONE".
func RiskFlags(overdue, clones, disputes, refunds, paid, selfDealing int) string {
	out := ""
	add := func(on bool, name string) {
		if on {
			if out != "" {
				out += ","
			}
			out += name
		}
	}
	add(overdue > 0, "OVERDUE")
	add(clones > 0, "CLONES")
	add(disputes > 0, "DISPUTES")
	add(RefundPercent(refunds, paid) > 10, "HIGH_REFUNDS")
	add(selfDealing > 0, "SELF_DEALING")
	if out == "" {
		return "NONE"
	}
	return out
}
