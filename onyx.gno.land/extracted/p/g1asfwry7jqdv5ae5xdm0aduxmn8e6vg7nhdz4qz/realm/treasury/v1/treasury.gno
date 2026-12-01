// Package treasury provides period budgets and validated approval sets.
package treasury

type Budget struct {
	limit       int64
	period      int64
	windowStart int64
	spent       int64
}

func NewBudget(limit, period, now int64) (Budget, bool) {
	if limit <= 0 || period <= 0 || now < 0 {
		return Budget{}, false
	}
	return Budget{limit: limit, period: period, windowStart: now}, true
}

func (b Budget) Refresh(now int64) Budget {
	if b.period > 0 && now >= b.windowStart && now-b.windowStart >= b.period {
		b.windowStart += (now - b.windowStart) / b.period * b.period
		b.spent = 0
	}
	return b
}

func (b Budget) Remaining(now int64) int64 {
	if now < b.windowStart {
		return 0
	}
	b = b.Refresh(now)
	return b.limit - b.spent
}

// Spend returns the accounting state after permitting a positive payment.
func (b Budget) Spend(now, amount int64) (Budget, bool) {
	if amount <= 0 || amount > b.Remaining(now) {
		return b, false
	}
	b = b.Refresh(now)
	b.spent += amount
	return b, true
}

type ApprovalSet struct {
	eligible []address
	voted    []address
	required int
}

func NewApprovalSet(eligible []address, required int) (ApprovalSet, bool) {
	if required < 1 || len(eligible) < required || len(eligible) > 32 {
		return ApprovalSet{}, false
	}
	unique := make(map[address]bool)
	for _, member := range eligible {
		if !member.IsValid() || unique[member] {
			return ApprovalSet{}, false
		}
		unique[member] = true
	}
	return ApprovalSet{eligible: append([]address{}, eligible...), required: required}, true
}

func (set ApprovalSet) Approve(member address) (ApprovalSet, bool) {
	for _, voter := range set.voted {
		if voter == member {
			return set, false
		}
	}
	for _, candidate := range set.eligible {
		if candidate == member {
			set.voted = append(append([]address{}, set.voted...), member)
			return set, true
		}
	}
	return set, false
}

func (set ApprovalSet) Count() int {
	return len(set.voted)
}

func (set ApprovalSet) Voters() []address {
	return append([]address{}, set.voted...)
}

func (set ApprovalSet) Ready() bool {
	return set.required > 0 && set.Count() >= set.required
}
