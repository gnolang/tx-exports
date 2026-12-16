// Package policy decides whether an agent's payment request may go ahead.
//
// It is pure: no state, no coins, no caller checks. The Tamias realm gathers
// the facts for one request into a Request, asks Evaluate for a Decision and
// then acts on it. Anyone can import this package to apply the same rules.
//
// The checks run in a fixed order and the first failure is the reason.
// Every limit comparison is written as `amount > limit - used` so that no sum
// can overflow, whatever amount a caller sends.
package policy

// Refusal codes, in the order they are checked.
const (
	JobNotActive           = "JOB_NOT_ACTIVE"
	JobExpired             = "JOB_EXPIRED"
	AgentNotInJob          = "AGENT_NOT_IN_JOB"
	AgentRevoked           = "AGENT_REVOKED"
	InvalidAmount          = "INVALID_AMOUNT"
	PayeeNotAllowed        = "PAYEE_NOT_ALLOWED"
	PerTxCapExceeded       = "PER_TX_CAP_EXCEEDED"
	AgentLimitExceeded     = "AGENT_LIMIT_EXCEEDED"
	CategoryBudgetExceeded = "CATEGORY_BUDGET_EXCEEDED"
	JobBudgetExceeded      = "JOB_BUDGET_EXCEEDED"
	JobUnderfunded         = "JOB_UNDERFUNDED"
	RateLimited            = "RATE_LIMITED"
)

// Approval modes. They replace the confusing "threshold 0 means approve
// everything" of earlier designs with an explicit choice.
const (
	ApproveNever  = "never"  // pay at once when every check passes
	ApproveAbove  = "above"  // hold payments above Threshold for an approver
	ApproveAlways = "always" // hold every payment for an approver
)

// Limit is a spending limit and what already counts against it.
// Used includes money paid and money reserved by pending approvals.
type Limit struct {
	Max  int64
	Used int64
}

// Left is what may still be spent. It is negative if Used exceeds Max,
// which the realm must never allow; Evaluate then refuses everything.
func (l Limit) Left() int64 { return l.Max - l.Used }

// Request is everything the rules need to judge one payment.
type Request struct {
	Now    int64 // block time, unix seconds
	Amount int64

	JobActive bool  // false when the job is paused or closed
	ExpiresAt int64 // 0 means the job never expires

	AgentKnown   bool
	AgentRevoked bool // the agent itself or any ancestor is revoked

	// Agent is the agent's own limit. Used counts its own payments and
	// reservations plus the limits carved out for its helpers.
	Agent Limit

	PayeeAllowed bool
	PerTxCap     int64 // 0 means no per-payment cap

	HasCategory bool  // the payee's category has a budget
	Category    Limit // only read when HasCategory

	Budget    Limit // Max is the job budget; Used is spent + reserved
	Deposited int64 // GNOT the owner has put into the job

	Window Window
}

// Decision is the result of Evaluate. Reason is empty when every check
// passed. For a limit refusal, Max and Left give the limit that failed and
// what was left under it, so a refusal record explains itself.
type Decision struct {
	Reason string
	Max    int64
	Left   int64
}

// OK reports whether every check passed.
func (d Decision) OK() bool { return d.Reason == "" }

type check struct {
	code string
	run  func(r Request) Decision
}

var pass = Decision{}

func refuse(code string, max, left int64) Decision {
	return Decision{Reason: code, Max: max, Left: left}
}

func overLimit(code string, amount int64, l Limit) Decision {
	if amount > l.Left() {
		return refuse(code, l.Max, l.Left())
	}
	return pass
}

// checks is the ordered rule list. Order matters: it decides which reason a
// request that breaks several rules is given.
var checks = []check{
	{JobNotActive, func(r Request) Decision {
		if !r.JobActive {
			return refuse(JobNotActive, 0, 0)
		}
		return pass
	}},
	{JobExpired, func(r Request) Decision {
		if r.ExpiresAt != 0 && r.Now >= r.ExpiresAt {
			return refuse(JobExpired, 0, 0)
		}
		return pass
	}},
	{AgentNotInJob, func(r Request) Decision {
		if !r.AgentKnown {
			return refuse(AgentNotInJob, 0, 0)
		}
		return pass
	}},
	{AgentRevoked, func(r Request) Decision {
		if r.AgentRevoked {
			return refuse(AgentRevoked, 0, 0)
		}
		return pass
	}},
	{InvalidAmount, func(r Request) Decision {
		if r.Amount <= 0 {
			return refuse(InvalidAmount, 0, 0)
		}
		return pass
	}},
	{PayeeNotAllowed, func(r Request) Decision {
		if !r.PayeeAllowed {
			return refuse(PayeeNotAllowed, 0, 0)
		}
		return pass
	}},
	{PerTxCapExceeded, func(r Request) Decision {
		if r.PerTxCap > 0 && r.Amount > r.PerTxCap {
			return refuse(PerTxCapExceeded, r.PerTxCap, r.PerTxCap)
		}
		return pass
	}},
	{AgentLimitExceeded, func(r Request) Decision {
		return overLimit(AgentLimitExceeded, r.Amount, r.Agent)
	}},
	{CategoryBudgetExceeded, func(r Request) Decision {
		if !r.HasCategory {
			return pass
		}
		return overLimit(CategoryBudgetExceeded, r.Amount, r.Category)
	}},
	{JobBudgetExceeded, func(r Request) Decision {
		return overLimit(JobBudgetExceeded, r.Amount, r.Budget)
	}},
	{JobUnderfunded, func(r Request) Decision {
		return overLimit(JobUnderfunded, r.Amount, Limit{Max: r.Deposited, Used: r.Budget.Used})
	}},
	{RateLimited, func(r Request) Decision {
		return r.Window.check(r.Now, r.Amount)
	}},
}

// Evaluate runs the checks in order and returns the first failure, or a
// passing Decision.
func Evaluate(r Request) Decision {
	for _, c := range checks {
		if d := c.run(r); !d.OK() {
			return d
		}
	}
	return pass
}

// Result is one check's outcome, for pages that show every rule.
type Result struct {
	Code     string
	Decision Decision
}

// Explain runs every check, even after a failure, so a page can show the
// whole picture for one request.
func Explain(r Request) []Result {
	out := make([]Result, 0, len(checks))
	for _, c := range checks {
		out = append(out, Result{Code: c.code, Decision: c.run(r)})
	}
	return out
}

// Codes returns the refusal codes in check order.
func Codes() []string {
	out := make([]string, 0, len(checks))
	for _, c := range checks {
		out = append(out, c.code)
	}
	return out
}

// NeedsApproval reports whether a payment that passed every check must wait
// for an approver. An unknown mode holds the payment (fail closed).
func NeedsApproval(mode string, threshold, amount int64) bool {
	switch mode {
	case ApproveNever:
		return false
	case ApproveAbove:
		return amount > threshold
	default:
		return true
	}
}

// ValidMode reports whether mode is one of the approval modes.
func ValidMode(mode string) bool {
	return mode == ApproveNever || mode == ApproveAbove || mode == ApproveAlways
}
