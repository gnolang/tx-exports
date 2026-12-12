package hireling

import "math"

// SlashVouchers cuts both voucher pools after a guilty verdict (PRD 5.1) and
// returns the total removed:
//
//	cut          = min(floor((A+I) * VoucherSlashBps / 10000), JobCollateral(price))
//	smaller pool loses floor(cut * smaller / (A+I))
//	larger pool loses cut - that
//
// A and I are the pools' TotalAmount. On a tie Active counts as the smaller
// pool (it loses the floor, Inactive the rest). A pool with TotalAmount 0 takes
// 0, and both empty returns 0. Shares are unchanged.
//
// Why this rule: rounding must never empty a pool that still has shares, or
// the next Deposit into it would divide by zero. cut <= 10% of the total, so
// the smaller pool s loses at most floor(0.1*s) < s (for s >= 1) and the
// larger pool L loses at most ceil(0.1*L) < L when L >= 2. L = 1 implies
// total <= 2 and cut = 0. So a pool with amount > 0 keeps amount > 0.
// It panics if price <= 0 or on overflow, before changing either pool.
func SlashVouchers(active, inactive *Pool, price int64) (removed int64) {
	limit := JobCollateral(price)
	a, i := active.TotalAmount, inactive.TotalAmount
	if a < 0 || i < 0 || a > math.MaxInt64-i {
		panic("hireling: invalid pool amounts")
	}
	total := a + i
	if total == 0 {
		return 0
	}
	cut := mulBps(total, VoucherSlashBps)
	if cut > limit {
		cut = limit
	}
	var fromActive, fromInactive int64
	if a <= i {
		fromActive = mulDiv(cut, a, total)
		fromInactive = cut - fromActive
	} else {
		fromInactive = mulDiv(cut, i, total)
		fromActive = cut - fromInactive
	}
	active.cut(fromActive)
	inactive.cut(fromInactive)
	return cut
}
