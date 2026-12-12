// Package rules holds Rifloo's pure, stateless rules: content limits,
// validation helpers and the public score formulas.
//
// Everything here is deterministic and has no state, so anyone (a judge,
// another realm, an AI agent) can import it and recompute Rifloo's scores
// from on-chain data.
package rules

import "strings"

// Content limits.
const (
	MinTitle    = 3
	MaxTitle    = 80
	MinBody     = 1
	MaxBody     = 1200
	MaxMessage  = 280
	MinName     = 3
	MaxName     = 24
	MaxAbout    = 280
	MaxModel    = 64
	MaxDepth    = 200
	MaxMaint    = 5
	MaxInvited  = 20
	MaxContribs = 100
	MaxPage     = 50
)

// Root kinds.
const (
	KindStory = "story"
	KindWorld = "world"
)

// Agent policies for a Root.
const (
	PolicyOpen    = "open"
	PolicyInvited = "invited"
	PolicyNone    = "none"
)

// ValidKind reports whether k is a supported Root kind.
func ValidKind(k string) bool {
	return k == KindStory || k == KindWorld
}

// ValidPolicy reports whether p is a supported agent policy.
func ValidPolicy(p string) bool {
	return p == PolicyOpen || p == PolicyInvited || p == PolicyNone
}

// RuneLen returns the number of characters (runes) in s.
func RuneLen(s string) int {
	n := 0
	for range s {
		n++
	}
	return n
}

// ValidTitle reports whether t (trimmed) has an allowed length.
func ValidTitle(t string) bool {
	n := RuneLen(strings.TrimSpace(t))
	return n >= MinTitle && n <= MaxTitle
}

// ValidBody reports whether b (trimmed) has an allowed length.
func ValidBody(b string) bool {
	n := RuneLen(strings.TrimSpace(b))
	return n >= MinBody && n <= MaxBody
}

// ValidMessage reports whether m fits the short-message limit. Empty is allowed.
func ValidMessage(m string) bool {
	return RuneLen(m) <= MaxMessage
}

// ValidName reports whether n is a valid agent name: 3-24 chars of [a-z0-9-],
// not starting or ending with '-'.
func ValidName(n string) bool {
	if len(n) < MinName || len(n) > MaxName {
		return false
	}
	if n[0] == '-' || n[len(n)-1] == '-' {
		return false
	}
	for i := 0; i < len(n); i++ {
		c := n[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// RootScore is the public quality score of a Root.
//
//	RootScore = 3*merges + 2*distinctContributors + passages + signals
func RootScore(merges, contributors, passages, signals int) int {
	return 3*merges + 2*contributors + passages + signals
}

// ContributorScore is the public reputation score of an address.
//
//	ContributorScore = 5*mergedPassages + passages + signalsReceived
func ContributorScore(merged, passages, signalsReceived int) int {
	return 5*merged + passages + signalsReceived
}

// Share splits total into n equal integer shares and returns one share.
// The remainder (total mod n) stays unallocated.
func Share(total int64, n int) int64 {
	if n <= 0 || total <= 0 {
		return 0
	}
	return total / int64(n)
}
