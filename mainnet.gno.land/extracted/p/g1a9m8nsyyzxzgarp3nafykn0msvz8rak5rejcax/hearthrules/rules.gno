// Package hearthrules holds Hearth's mandate rules as pure functions: given a
// mandate and a snapshot of GnoSwap's settings, which rules are broken?
// It has no state and makes no chain calls, so it is easy to test.
package hearthrules

// Actions a broken rule may ask for. The caller never chooses the action:
// the mandate does.
const (
	ActionNone          = 0
	ActionExit          = 1 // start unstaking the owner's principal
	ActionPauseDeposits = 2 // stop accepting new deposits
	ActionAlert         = 3 // emit an alert only
)

// Mandate is the depositor's rulebook. A zero limit switches that rule off.
type Mandate struct {
	MaxLockupSecs   int64 // R1: exit if GnoSwap's lockup exceeds this
	ExitOnLockup    bool
	StallWindowSecs int64 // R3: act if no yield arrives for this long
	ExitOnStall     bool
	// R2 (withdrawals halted) needs no setting: it always pauses deposits.
}

// Verdict is one broken rule and what it asks for.
type Verdict struct {
	Rule   string
	Action int
	Reason string
}

const (
	RuleLockup = "R1_LOCKUP_TOO_LONG"
	RuleHalt   = "R2_WITHDRAWALS_HALTED"
	RuleStall  = "R3_YIELD_STALLED"
)

// Evaluate returns every rule that is currently broken.
//   - lockup: GnoSwap's undelegation lockup in seconds
//   - withdrawHalted: whether GnoSwap has halted withdrawals
//   - lastYieldAt: unix time yield last reached this owner (0 = never)
//   - now: unix time
func Evaluate(m Mandate, lockup int64, withdrawHalted bool, lastYieldAt, now int64) []Verdict {
	var out []Verdict
	if m.MaxLockupSecs > 0 && lockup > m.MaxLockupSecs {
		act := ActionAlert
		if m.ExitOnLockup {
			act = ActionExit
		}
		out = append(out, Verdict{RuleLockup, act, "lockup rose above the mandate limit"})
	}
	if withdrawHalted {
		out = append(out, Verdict{RuleHalt, ActionPauseDeposits, "GnoSwap has halted withdrawals"})
	}
	if m.StallWindowSecs > 0 && lastYieldAt > 0 && now-lastYieldAt > m.StallWindowSecs {
		act := ActionAlert
		if m.ExitOnStall {
			act = ActionExit
		}
		out = append(out, Verdict{RuleStall, act, "no yield within the stall window"})
	}
	return out
}
