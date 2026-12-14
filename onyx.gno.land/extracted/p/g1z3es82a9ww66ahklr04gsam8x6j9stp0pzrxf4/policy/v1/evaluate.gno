package policy

// Reason codes returned by Evaluate.
const (
	ReasonOK                   = "ok"
	ReasonRevoked              = "revoked"
	ReasonExpired              = "expired"
	ReasonOutsideExecutionDate = "outside_execution_date"
	ReasonPayeeNotAllowed      = "payee_not_allowed"
	ReasonAmountOutOfRange     = "amount_out_of_range"
	ReasonBudgetExceeded       = "budget_exceeded"
	ReasonRecurrenceExceeded   = "recurrence_exceeded"
	ReasonNeedsApproval        = "needs_approval"
)

// Counters is the mutable spend state of one grant. Spent never resets;
// PeriodSpent and PeriodCount belong to the window starting at PeriodStart.
type Counters struct {
	Spent       int64
	PeriodSpent int64
	PeriodCount int
	PeriodStart int64
}

// Request is one payment attempt.
type Request struct {
	Payee  string
	Amount int64
	Now    int64
}

// Roll returns c moved to the fixed window containing now, resetting the
// period counters when the window changed. An unknown period is one window
// spanning all time, so period limits never reset.
func (c Counters) Roll(m Rules, now int64) Counters {
	var start int64
	if n := PeriodSeconds(m.Period); n > 0 {
		start = now - now%n
	}
	if start != c.PeriodStart {
		c.PeriodSpent = 0
		c.PeriodCount = 0
		c.PeriodStart = start
	}
	return c
}

// exceeds reports whether a+b > limit, treating int64 overflow as exceeded.
func exceeds(a, b, limit int64) bool {
	if a < 0 || b < 0 {
		return true
	}
	sum := a + b
	return sum < a || sum > limit
}

// Evaluate checks a request against rules and counters in fixed precedence
// order and returns a reason code. It does not mutate its inputs.
func Evaluate(m Rules, c Counters, r Request, revoked bool) string {
	if revoked {
		return ReasonRevoked
	}
	if m.Expires > 0 && r.Now >= m.Expires {
		return ReasonExpired
	}
	if m.NotBefore > 0 && r.Now < m.NotBefore {
		return ReasonOutsideExecutionDate
	}
	allowed := false
	for _, p := range m.Payees {
		if p == r.Payee {
			allowed = true
			break
		}
	}
	if !allowed {
		return ReasonPayeeNotAllowed
	}
	if r.Amount <= 0 || (m.Min > 0 && r.Amount < m.Min) || (m.Max > 0 && r.Amount > m.Max) {
		return ReasonAmountOutOfRange
	}
	if exceeds(c.Spent, r.Amount, m.Budget) {
		return ReasonBudgetExceeded
	}
	rc := c.Roll(m, r.Now)
	if m.PeriodBudget > 0 && exceeds(rc.PeriodSpent, r.Amount, m.PeriodBudget) {
		return ReasonRecurrenceExceeded
	}
	if m.Recurrence > 0 && rc.PeriodCount+1 > m.Recurrence {
		return ReasonRecurrenceExceeded
	}
	if m.ApproveAbove > 0 && r.Amount > m.ApproveAbove {
		return ReasonNeedsApproval
	}
	return ReasonOK
}

// Apply rolls c to now and records a spend of amount.
func Apply(m Rules, c Counters, amount, now int64) Counters {
	c = c.Roll(m, now)
	c.Spent += amount
	c.PeriodSpent += amount
	c.PeriodCount++
	return c
}

// Release undoes a spend of amount made at time at. Period counters are
// touched only if at lies in the current window.
func Release(c Counters, amount, at int64, m Rules) Counters {
	c.Spent = floor0(c.Spent - amount)
	n := PeriodSeconds(m.Period)
	if at >= c.PeriodStart && (n == 0 || at < c.PeriodStart+n) {
		c.PeriodSpent = floor0(c.PeriodSpent - amount)
		if c.PeriodCount > 0 {
			c.PeriodCount--
		}
	}
	return c
}

func floor0(v int64) int64 {
	if v < 0 {
		return 0
	}
	return v
}
