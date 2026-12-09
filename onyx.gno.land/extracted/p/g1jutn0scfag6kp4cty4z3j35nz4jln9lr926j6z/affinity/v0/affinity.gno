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
// namespace a consumer picks for itself ("example:", "dao:grants"), checked by
// [ValidateScope].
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

// Suggestion is somebody two hops away, with the score that ranked them.
type Suggestion struct {
	Addr address
	// Score is the sum over every shared mutual friend b of
	// Mutual(a, b) * Mutual(b, c) / 100.
	Score int
	// Via is how many mutual friends contributed to Score.
	Via int
}

// Match is one filled slot of somebody's match list.
type Match struct {
	Addr address
	// Score is the mutual affinity the slot was won with.
	Score int
}

// Reader is everything a consumer can ask an affinity graph. Every method is
// a read: an implementation hands this out freely, so nothing reachable from
// it may change state.
//
// Lists are bounded by the limit the caller passes and by the
// implementation's own caps; an implementation documents both. Ordering is
// always deterministic: by weight or score descending, ties broken by
// address ascending.
type Reader interface {
	// Edge is from's declared affinity for to, if any.
	Edge(scope string, from, to address) (Edge, bool)
	// Out is what from declared, strongest first.
	Out(scope string, from address, limit int) []Edge
	// In is what others declared about to. Anybody can add one, so an
	// implementation may return them in address order rather than ranked.
	In(scope string, to address, limit int) []Edge
	// Mutual is MutualOf(w(a,b), w(b,a)).
	Mutual(scope string, a, b address) int
	// Suggest ranks people two mutual hops from a, excluding anyone a already
	// declared something about and anyone either side keeps away.
	Suggest(scope string, a address, n int) []Suggestion
	// Cluster is a's community label, an address standing for the group. It
	// is a's own address until a has mutual ties.
	Cluster(scope string, a address) address
	// Matches is a's current match list, strongest first.
	Matches(scope string, a address) []Match
}

// Profile is what a person says about themselves, in an implementation that
// stores one. Bio is raw caller text: escape it before rendering it.
type Profile struct {
	Interests []string
	Bio       string
}

// Rich is a Reader that also carries per-edge context and per-person
// profiles. A consumer that can use them type-asserts for it and falls back
// to the plain Reader when it is absent.
type Rich interface {
	Reader
	// Tags is the context from attached to its edge to to, if any.
	Tags(scope string, from, to address) []string
	// Profile is a's self-description, if a wrote one.
	Profile(a address) (Profile, bool)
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
