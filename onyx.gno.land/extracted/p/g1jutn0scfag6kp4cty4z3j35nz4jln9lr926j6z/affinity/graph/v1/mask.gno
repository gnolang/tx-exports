package graph

import (
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v1"
)

// masked is a parent seen from a child graph, with the child's own scopes cut
// out. A child owns the scopes under its prefix outright: if it read its
// parent's rows there too, a parent write (anybody's, on a parent with a
// wider prefix) would change an edge under derived rows the child computed
// earlier and keeps masking, so a veto would leave a match standing and a
// match list could hold one person twice. Isolation is the fix that needs no
// cooperation from the parent.
type masked struct {
	r      lineage.Reader
	prefix string
}

func (m masked) hidden(key string) bool {
	s, ok := scopeOf(key)
	return ok && strings.HasPrefix(s, m.prefix)
}

func (m masked) Get(key string) (string, bool) {
	if m.hidden(key) {
		return "", false
	}
	return m.r.Get(key)
}

func (m masked) Has(key string) bool {
	_, ok := m.Get(key)
	return ok
}

// wholly reports whether every key of [start, end) is hidden, which is the
// case for every range this package reads: one table, one scope.
func (m masked) wholly(start, end string) bool {
	if start == "" || end == "" || !m.hidden(start) {
		return false
	}
	s1, _ := scopeOf(start)
	s2, ok := scopeOf(end)
	return ok && s1 == s2 && start[:strings.IndexByte(start, '/')] == end[:strings.IndexByte(end, '/')]
}

func (m masked) Iterate(start, end string, cb func(key, value string) bool) bool {
	if m.wholly(start, end) {
		return false
	}
	return m.r.Iterate(start, end, func(k, v string) bool {
		if m.hidden(k) {
			return false
		}
		return cb(k, v)
	})
}

func (m masked) ReverseIterate(start, end string, cb func(key, value string) bool) bool {
	if m.wholly(start, end) {
		return false
	}
	return m.r.ReverseIterate(start, end, func(k, v string) bool {
		if m.hidden(k) {
			return false
		}
		return cb(k, v)
	})
}

// Depth keeps the chain bound honest through the mask.
func (m masked) Depth() int {
	if d, ok := m.r.(interface{ Depth() int }); ok {
		return d.Depth()
	}
	return 1
}
