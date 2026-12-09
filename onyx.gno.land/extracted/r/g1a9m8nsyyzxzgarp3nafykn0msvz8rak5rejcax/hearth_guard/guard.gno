// Package hearth_guard reads GnoSwap's live settings and says which of an
// owner's mandate rules are broken. It holds no money and no state: it only
// reports. The vault decides what to do with the answer, using only actions
// the mandate allows.
package hearth_guard

import (
	"gno.land/p/g1a9m8nsyyzxzgarp3nafykn0msvz8rak5rejcax/hearthrules"
	"gno.land/r/gnoswap/gov/staker"
	halt "gno.land/r/gnoswap/halt/v1"
)

// Snapshot returns GnoSwap's current lockup (seconds) and whether withdrawals
// are halted.
func Snapshot() (int64, bool) {
	return staker.GetUnDelegationLockupPeriod(), halt.IsHaltedWithdraw()
}

// Check returns every rule of the mandate that is broken right now.
func Check(m hearthrules.Mandate, lastYieldAt, now int64) []hearthrules.Verdict {
	lockup, halted := Snapshot()
	return hearthrules.Evaluate(m, lockup, halted, lastYieldAt, now)
}

// Render shows the live values Guard compares against.
func Render(path string) string {
	lockup, halted := Snapshot()
	out := "# Hearth guard\n\nLive GnoSwap settings that mandates are checked against.\n\n"
	out += "- Undelegation lockup: " + itoa(lockup) + " seconds\n"
	if halted {
		out += "- Withdrawals: HALTED\n"
	} else {
		out += "- Withdrawals: open\n"
	}
	return out
}

func itoa(v int64) string {
	if v == 0 {
		return "0"
	}
	neg := v < 0
	if neg {
		v = -v
	}
	var b []byte
	for v > 0 {
		b = append([]byte{byte('0' + v%10)}, b...)
		v /= 10
	}
	if neg {
		b = append([]byte{'-'}, b...)
	}
	return string(b)
}
