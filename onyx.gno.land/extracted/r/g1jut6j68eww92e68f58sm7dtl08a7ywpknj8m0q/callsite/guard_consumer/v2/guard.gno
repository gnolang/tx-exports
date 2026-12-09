package guard_consumer

import (
	"strings"
	ledger "gno.land/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v2"
)

type Decision string

const (
	ALLOW Decision = "ALLOW"
	BLOCK Decision = "BLOCK"
	HOLD  Decision = "HOLD"
)

const tracked = "lamplighter"
var switched = make(map[string]bool)

// This demonstration has two named migration slots. Each one is bound to a
// specific source and target by the ledger receipt. A pinned-v1 control has
// no upgrade target in this guard.
func Evaluate(slot string) Decision {
	if slot != "taproom-v1" && slot != "taproom-v3" { return HOLD }
	if ledger.MustMigrate(tracked, slot) { return BLOCK }
	if ledger.StatusOf(tracked, slot) == ledger.COMPATIBLE { return ALLOW }
	return HOLD
}

// TrySwitch records the new binding for the calling actor and slot only when
// the ledger approves it. A rejected switch leaves the binding untouched.
func TrySwitch(cur realm, slot string) Decision {
	d := Evaluate(slot)
	if d == ALLOW {
		switched[string(cur.Previous().Address())+"/"+slot] = true
	}
	return d
}

func Switched(actor, slot string) bool { return switched[actor+"/"+slot] }

func Render(path string) string {
	if strings.Trim(path, "/") != "" { return "# Route unavailable\n\n[Migration guard](/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/guard_consumer/v2)" }
	return "# Migration guard\n\nCallsite Ledger reference consumer · Lamplighter registry v1 → v2\n\n" +
		"| Migration slot | Decision |\n|---|---|\n" +
		"| Taproom v1 | " + string(Evaluate("taproom-v1")) + " |\n" +
		"| Taproom v3 | " + string(Evaluate("taproom-v3")) + " |\n" +
		"| Unknown slot | " + string(Evaluate("unknown")) + " |\n\n" +
		"[Open the source receipt](/r/g1jut6j68eww92e68f58sm7dtl08a7ywpknj8m0q/callsite/ledger/v2:diff/lamplighter)"
}
