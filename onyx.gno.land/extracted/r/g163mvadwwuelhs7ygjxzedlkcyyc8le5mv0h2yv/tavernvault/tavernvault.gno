// Package tavernvault is a consumer of Stiles: a vault that only enrols
// reward realms Stiles reports as VERIFIED. It holds no funds; it exists to
// show that Stiles' verdict changes what other realms are willing to do,
// with one imported read.
package tavernvault

import (
	"chain"
	"strings"

	"gno.land/r/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles"
)

var enrolled []string

// Enroll admits a realm only if Stiles reports it VERIFIED right now.
func Enroll(cur realm, target string) {
	if !stiles.IsVerified(target) {
		panic("NOT_VERIFIED: " + stiles.StatusOf(target))
	}
	if IsEnrolled(target) {
		panic("ALREADY_ENROLLED: " + target)
	}
	enrolled = append(enrolled, target)
	chain.Emit("Enrolled", "target", target, "by", cur.Previous().Address().String())
}

// IsEnrolled reports whether target was admitted.
func IsEnrolled(target string) bool {
	for _, e := range enrolled {
		if e == target {
			return true
		}
	}
	return false
}

// Render lists enrolled realms with their status as Stiles reports it now.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Tavern Vault\n\n")
	b.WriteString("Admits a reward realm only when `stiles.IsVerified(path)` is true at enrolment time:\n\n")
	b.WriteString("```go\nif !stiles.IsVerified(target) {\n\tpanic(\"NOT_VERIFIED: \" + stiles.StatusOf(target))\n}\n```\n\n")
	if len(enrolled) == 0 {
		b.WriteString("No realm enrolled yet.\n")
		return b.String()
	}
	b.WriteString("| Enrolled realm | Status now |\n|---|---|\n")
	for _, e := range enrolled {
		b.WriteString("| " + e + " | " + stiles.StatusOf(e) + " |\n")
	}
	return b.String()
}
