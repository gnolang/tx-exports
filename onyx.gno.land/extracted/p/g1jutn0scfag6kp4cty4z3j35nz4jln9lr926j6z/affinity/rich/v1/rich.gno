// Package rich is the optional half of the affinity ABI: per-edge context and
// per-person profiles, for an affinity graph that stores them.
//
// It lives apart from the affinity package on purpose. The base Reader is
// what every consumer depends on, and it should never change because a
// profile gained a field; this package can take a new major for that while
// the base stays put. A consumer that can use tags or profiles type-asserts a
// plain affinity.Reader for a [Reader] and falls back when it is absent:
//
//	if rr, ok := r.(rich.Reader); ok {
//		p, _ := rr.Profile(addr)
//	}
//
// The implementation is the graph package's Rich, which the second
// generation of the canonical realm hands out (r/moul/affinity/gen2).
package rich

import "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"

// Profile is what a person says about themselves. Interests are words an
// implementation checked at write time; Bio is raw caller text: escape it
// before rendering it.
type Profile struct {
	Interests []string
	Bio       string
}

// Reader is an affinity.Reader that also carries per-edge context and
// per-person profiles.
type Reader interface {
	affinity.Reader
	// Tags is the context from attached to its edge to to; nil when there is
	// none or the edge itself is gone.
	Tags(scope string, from, to address) []string
	// Profile is a's self-description, if a wrote one. Profiles are global
	// on purpose: a person describes themselves once, not per scope.
	Profile(a address) (Profile, bool)
}
