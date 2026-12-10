// Package affinity is the interface and the value types of an affinity graph,
// and nothing else: no state, no storage, no dependency outside the standard
// library.
//
// It is the cross-version ABI. A realm that only wants to READ who likes whom
// depends on this package alone and accepts any [Reader]: the canonical
// realm's first generation, its richer successor, a scoped copy running in
// somebody else's ecosystem, or an implementation that has nothing to do with
// this repository. Swapping the implementation never touches the consumer.
//
// # The model
//
// An [Edge] is one person's declared affinity for another, a weight from -100
// to 100 inside a scope. Scope "" is the global graph; anything else is a
// namespace ("example:", "dao:grants"), checked by [ValidateScope]. Scopes
// are names, not ownership: a graph that accepts every scope lets anybody
// write any of them, and a consumer that wants a scope to itself runs its own
// graph over that prefix (the graph package's NewChild hides the parent's
// rows there).
//
// Affinity is not trust. Nobody vouches for anybody, nothing is at stake, and
// the only signal that counts for discovery is RECIPROCITY: [MutualOf] is the
// smaller of the two weights when both are positive and zero otherwise, so a
// one-sided crush, however strong, moves nothing. A negative weight means
// "keep away" and vetoes the pair outright.
//
// The implementation that ships beside this package is the graph package
// under it; the reasoning, the Gale-Shapley analysis and the gas bounds are in
// DESIGN.md next to this file.
package affinity

import (
	"errors"
	"strconv"
)

const (
	// MinWeight is the strongest "keep away".
	MinWeight = -100
	// MaxWeight is the strongest affinity.
	MaxWeight = 100
	// MaxScopeLen bounds a scope name in bytes. Every key an implementation
	// stores carries it, so it is a storage cost as much as a naming rule.
	MaxScopeLen = 32
	// Global is the scope every implementation starts with.
	Global = ""
)

// Edge is one declared affinity: From feels Weight about To, inside Scope,
// as last written at block Height.
type Edge struct {
	From   address
	To     address
	Weight int
	Height int64
	Scope  string
}

// Suggestion is somebody a may like, with the score that ranked them.
type Suggestion struct {
	Addr address
	// Score is implementation-defined; higher ranks first. (The graph
	// package sums Mutual(a, b) * Mutual(b, c) / 100 over shared ties b.)
	Score int
	// Via is how many of a's ties led to Addr.
	Via int
}

// Match is an address with a mutual score: a filled slot of somebody's match
// list, or one of their mutual ties.
type Match struct {
	Addr address
	// Score is the pair's current mutual affinity.
	Score int
}

// Reader is everything a consumer can ask an affinity graph. Every method is
// a read: an implementation hands this out freely, so nothing reachable from
// it may change state.
//
// Lists are bounded by the limit the caller passes (a limit of 0 or less
// means the implementation's own cap) and by that cap; an implementation
// documents it. Ordering is always deterministic: Out, Mutuals and Matches
// by weight or score descending, ties by address ascending; Suggest by score,
// then Via, descending, then address; In by address.
type Reader interface {
	// Edge is from's declared affinity for to, if any.
	Edge(scope string, from, to address) (Edge, bool)
	// Out is what from declared, strongest first.
	Out(scope string, from address, limit int) []Edge
	// In is what others declared about to, in address order, starting after
	// the address after ("" for the start), so a caller can page through all
	// of them: anybody can add one, so ranking would mean reading every one.
	In(scope string, to, after address, limit int) []Edge
	// Mutual is MutualOf(w(a,b), w(b,a)).
	Mutual(scope string, a, b address) int
	// Mutuals is everyone a has a mutual tie with, strongest first: a's
	// people.
	Mutuals(scope string, a address, limit int) []Match
	// Suggest ranks people a may like, excluding anyone a already declared
	// something about and anyone who keeps a away.
	Suggest(scope string, a address, limit int) []Suggestion
	// Cluster is a's community label, an address standing for the group. It
	// is a's own address until a has mutual ties.
	Cluster(scope string, a address) address
	// Matches is a's current match list, strongest first.
	Matches(scope string, a address, limit int) []Match
}

// ValidateScope accepts "" (global) and any name of at most MaxScopeLen bytes
// drawn from a-z, 0-9, ':', '_' and '-'. The charset keeps a scope safe as a
// storage key segment and as rendered markdown without escaping.
func ValidateScope(scope string) error {
	if len(scope) > MaxScopeLen {
		return errors.New("affinity: scope is " + strconv.Itoa(len(scope)) +
			" bytes, the limit is " + strconv.Itoa(MaxScopeLen))
	}
	for i := 0; i < len(scope); i++ {
		c := scope[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == ':' || c == '_' || c == '-'
		if !ok {
			return errors.New("affinity: scope may only use a-z 0-9 : _ - (byte " +
				strconv.Itoa(i) + " is not one of them)")
		}
	}
	return nil
}

// ValidateWeight accepts MinWeight..MaxWeight. Zero is valid and means "no
// edge": an implementation removes the edge rather than storing a zero.
func ValidateWeight(w int) error {
	if w < MinWeight || w > MaxWeight {
		return errors.New("affinity: weight " + strconv.Itoa(w) + " is outside " +
			strconv.Itoa(MinWeight) + ".." + strconv.Itoa(MaxWeight))
	}
	return nil
}

// MutualOf is the reciprocal affinity of a pair given both directed weights:
// the smaller one when both are positive, zero otherwise. A one-sided edge
// is worth nothing and a negative one on either side vetoes the pair.
func MutualOf(ab, ba int) int {
	if ab <= 0 || ba <= 0 {
		return 0
	}
	if ab < ba {
		return ab
	}
	return ba
}

// Vetoed reports whether either side keeps the other away.
func Vetoed(ab, ba int) bool { return ab < 0 || ba < 0 }
