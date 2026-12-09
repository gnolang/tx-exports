package guard_consumer

import (
	"strings"

	ledger "gno.land/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v3"
)

type Decision string

const (
	ALLOW Decision = "ALLOW"
	BLOCK Decision = "BLOCK"
	HOLD  Decision = "HOLD"
)

type slot struct{ receipt, caller string }
type binding struct {
	actor  string
	target slot
}

var switched = make(map[binding]bool)
var recorded = make(map[slot]Decision)
var evaluations []slot

// Evaluate is a read-only decision for a named caller in any receipt.
func Evaluate(receiptID, callerID string) Decision {
	switch ledger.StatusOf(receiptID, callerID) {
	case ledger.BREAKING:
		return BLOCK
	case ledger.COMPATIBLE:
		return ALLOW
	default:
		return HOLD
	}
}

// TrySwitch records this evaluation. Only ALLOW changes the actor's binding.
func TrySwitch(cur realm, receiptID, callerID string) Decision {
	target := slot{receiptID, callerID}
	d := Evaluate(receiptID, callerID)
	if _, seen := recorded[target]; !seen {
		evaluations = append(evaluations, target)
	}
	recorded[target] = d
	if d == ALLOW {
		switched[binding{string(cur.Previous().Address()), target}] = true
	}
	return d
}

func Switched(actor, receiptID, callerID string) bool {
	return switched[binding{actor, slot{receiptID, callerID}}]
}

func Render(path string) string {
	if strings.Trim(path, "/") != "" {
		return "# Route unavailable\n\n[Migration guard](/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/guard_consumer/v3)"
	}
	var b strings.Builder
	b.WriteString("# Migration guard\n\nRecorded upgrade evaluations. [Open Callsite Ledger](/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v3)\n\n| Receipt | Caller | Decision |\n|---|---|---|\n")
	for _, target := range evaluations {
		// Keep arbitrary unknown names from becoming Markdown in the public table.
		if recorded[target] == HOLD {
			b.WriteString("| " + safeCell(target.receipt) + " | " + safeCell(target.caller) + " | HOLD |\n")
		} else {
			b.WriteString("| " + target.receipt + " | [" + target.caller + "](/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v3:caller/" + target.receipt + "/" + target.caller + ") | " + string(recorded[target]) + " |\n")
		}
	}
	return b.String()
}

func safeCell(value string) string {
	var b strings.Builder
	for _, r := range value {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == ':' {
			b.WriteRune(r)
		} else {
			b.WriteString("?")
		}
	}
	return b.String()
}
