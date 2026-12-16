// Package tavernvault is a consumer of Stiles: a vault that only enrols
// reward realms Stiles reports as VERIFIED, with no rule change pending. It
// holds no funds; it exists to show that Stiles' verdict changes what other
// realms are willing to do, with a few imported reads.
package tavernvault

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles"
)

// MaxShown bounds the realms Render lists.
const MaxShown = 50

var (
	enrolled avl.Tree // path -> enrolment order (int)
	order    []string // paths in enrolment order
)

// Enroll admits a realm only if Stiles reports it VERIFIED right now and no
// rule change is pending: a pending version will activate by height alone,
// and VERIFIED only covers the rules active now.
func Enroll(cur realm, target string) {
	if !stiles.IsVerified(target) {
		panic("NOT_VERIFIED: " + stiles.StatusOf(target))
	}
	for _, f := range stiles.Flags(target) {
		if f == stiles.FlagRuleChangePending {
			v, at := stiles.PendingRules(target)
			panic("RULE_CHANGE_PENDING: rules v" + strconv.Itoa(v) + " activate at block " + strconv.FormatInt(at, 10))
		}
	}
	if IsEnrolled(target) {
		panic("ALREADY_ENROLLED: " + target)
	}
	enrolled.Set(target, len(order))
	order = append(order, target)
	chain.Emit("Enrolled", "target", target, "by", cur.Previous().Address().String())
}

// IsEnrolled reports whether target was admitted.
func IsEnrolled(target string) bool { return enrolled.Has(target) }

// Count is how many realms were admitted.
func Count() int { return len(order) }

// Render lists the newest enrolled realms with their status as Stiles reports it now.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Tavern Vault\n\n")
	b.WriteString("Admits a reward realm only when `stiles.IsVerified(path)` is true at enrolment time and no rule change is pending:\n\n")
	b.WriteString("```go\nif !stiles.IsVerified(target) {\n\tpanic(\"NOT_VERIFIED: \" + stiles.StatusOf(target))\n}\n```\n\n")
	if len(order) == 0 {
		b.WriteString("No realm enrolled yet.\n")
		return b.String()
	}
	first := 0
	if len(order) > MaxShown {
		first = len(order) - MaxShown
		b.WriteString("The newest " + strconv.Itoa(MaxShown) + " of " + strconv.Itoa(len(order)) + " enrolled realms.\n\n")
	}
	b.WriteString("| Enrolled realm | Status now |\n|---|---|\n")
	for i := len(order) - 1; i >= first; i-- {
		e := order[i]
		b.WriteString("| " + e + " | " + stiles.StatusOf(e) + " |\n")
	}
	return b.String()
}
