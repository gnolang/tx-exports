// Package firststeps is the reference walk-through for Journeyman trial 1.
// It is a normal learner realm: it lives in its deployer's namespace and
// asks the guild to grade Greet.
package firststeps

import "gno.land/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman"

// Greet answers trial 1.
func Greet(name string) string {
	return "Hello, " + name + "!"
}

var lastVerdict string

// Prove asks the guild to grade Greet and remembers the verdict.
func Prove(cur realm) string {
	lastVerdict = journeyman.SubmitGreet(cross(cur), Greet)
	return lastVerdict
}

// Render shows the last verdict.
func Render(_ string) string {
	if lastVerdict == "" {
		return "# First steps\n\nNot graded yet. Call `Prove`.\n"
	}
	return "# First steps\n\nLast verdict from the guild:\n\n> " + lastVerdict + "\n\n[Open the guild hall](/r/g1gw5uq9a0j2l2z4hr0fsucs4phchygwnu5jzlxx/journeyman)\n"
}
