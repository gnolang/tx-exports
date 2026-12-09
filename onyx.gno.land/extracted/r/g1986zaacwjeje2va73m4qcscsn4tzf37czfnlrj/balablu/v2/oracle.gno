package balablu

// The truth oracle: read-only functions any other Gno realm can call after
// importing this one. A DAO could pay out only once BalaBlu rules a claim
// FACT, a launchpad could show a project's checklist score, a lending app
// could refuse tokens the crowd thinks have an admin mint.
//
//	import balablu "gno.land/r/<deployer>/balablu"
//	if settled, fact := balablu.Outcome(12); settled && fact { … }

// ClaimCount is how many claims exist (ids run 1..ClaimCount).
func ClaimCount() int { return len(claims) }

// Odds is the crowd's chance that claim id is a FACT, in basis points
// (0..10000). Settled claims return 10000 or 0; unknown or void ones -1.
func Odds(id int) int64 {
	c := getClaim(id)
	if c == nil || c.Status == StatusVoid {
		return -1
	}
	switch c.Status {
	case StatusFact:
		return 10000
	case StatusBalablu:
		return 0
	}
	return c.YesBP()
}

// Outcome says whether claim id is settled and, if so, whether it is a FACT.
func Outcome(id int) (settled bool, fact bool) {
	c := getClaim(id)
	if c == nil {
		return false, false
	}
	switch c.Status {
	case StatusFact:
		return true, true
	case StatusBalablu:
		return true, false
	}
	return false, false
}

// ClaimText is the claim's sentence ("" if unknown).
func ClaimText(id int) string {
	c := getClaim(id)
	if c == nil {
		return ""
	}
	return c.Text
}

// ProjectChecklist is a project's checklist score in basis points: how much of
// its due-diligence checklist the crowd believes is true.
func ProjectChecklist(slug string) int64 {
	bp, _, _ := ProjectScore(slug)
	return bp
}

// PlayerTruthScore is a player's truth score, 0..100.
func PlayerTruthScore(a address) int64 { return TruthScore(stats[a]) }
