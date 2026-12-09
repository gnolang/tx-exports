package graph

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
)

// The extension format: what a richer successor stores in its OWN map, beside
// a base graph it does not own. Tags are keyed exactly like the base edge row
// they qualify, so a lineage.Join pairs the two; profiles have no base row.
//
//	o/<scope>/<from>/<to> -> "tag,tag"            per-edge context
//	p/<addr>              -> "<interest,...>\n<bio>"

const (
	// MaxTags bounds the context on one edge.
	MaxTags = 5
	// MaxTagLen bounds one tag, and one interest.
	MaxTagLen = 16
	// MaxInterests bounds a profile's interests.
	MaxInterests = 8
	// MaxBio bounds a profile's bio, in bytes.
	MaxBio = 280
)

// EdgeKey is the row key of from's edge to to, the key a successor uses to
// attach fields to an edge.
func EdgeKey(scope string, from, to address) string { return edgeKey(scope, from, to) }

// OutRange is the [start, end) range of from's edges in scope.
func OutRange(scope string, from address) (string, string) {
	return prefixRange(outPrefix(scope, from))
}

// ProfileKey is where a's profile lives in an extension map.
func ProfileKey(a address) string { return "p/" + a.String() }

// ParseWords splits a comma-separated list and checks every word against
// [a-z0-9-], at most maxLen bytes, at most maxN words. Empty items are
// dropped. Checking the charset at write time is what lets a Render print the
// words without escaping.
func ParseWords(s string, maxN, maxLen int) ([]string, error) {
	var out []string
	for _, w := range strings.Split(s, ",") {
		w = strings.TrimSpace(w)
		if w == "" {
			continue
		}
		if len(w) > maxLen {
			return nil, errors.New("graph: " + strconv.Quote(w) + " is longer than " + strconv.Itoa(maxLen) + " bytes")
		}
		for i := 0; i < len(w); i++ {
			c := w[i]
			if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
				return nil, errors.New("graph: words may only use a-z 0-9 -")
			}
		}
		out = append(out, w)
	}
	if len(out) > maxN {
		return nil, errors.New("graph: at most " + strconv.Itoa(maxN) + " words")
	}
	return out, nil
}

// EncodeProfile validates and encodes a profile for an extension map.
func EncodeProfile(interests, bio string) (string, error) {
	words, err := ParseWords(interests, MaxInterests, MaxTagLen)
	if err != nil {
		return "", err
	}
	if len(bio) > MaxBio {
		return "", errors.New("graph: bio is " + strconv.Itoa(len(bio)) + " bytes, the limit is " + strconv.Itoa(MaxBio))
	}
	return strings.Join(words, ",") + "\n" + bio, nil
}

func decodeProfile(raw string) affinity.Profile {
	i := strings.Index(raw, "\n")
	if i < 0 {
		return affinity.Profile{}
	}
	var p affinity.Profile
	if raw[:i] != "" {
		p.Interests = strings.Split(raw[:i], ",")
	}
	p.Bio = raw[i+1:]
	return p
}

// Rich is a base graph View joined with an extension map: affinity.Rich.
// The base is read live, so every write the base receives, through whatever
// path, is visible here at once.
type Rich struct {
	View
	ext lineage.Reader
}

// Enrich joins base with ext.
func Enrich(base View, ext lineage.Reader) Rich { return Rich{View: base, ext: ext} }

// Tags is the context from attached to its edge to to.
func (r Rich) Tags(scope string, from, to address) []string {
	raw, ok := r.ext.Get(edgeKey(scope, from, to))
	if !ok || raw == "" {
		return nil
	}
	return strings.Split(raw, ",")
}

// Profile is a's self-description.
func (r Rich) Profile(a address) (affinity.Profile, bool) {
	raw, ok := r.ext.Get(ProfileKey(a))
	if !ok {
		return affinity.Profile{}, false
	}
	return decodeProfile(raw), true
}

// TaggedEdge is an edge with the context its author attached.
type TaggedEdge struct {
	affinity.Edge
	Tags []string
}

// OutTagged is from's edges with their tags, in key order, at most limit
// (capped at MaxList). It walks the base and the extension as one with
// lineage.Join, so a tag whose edge is gone (removed through the base
// directly, never through the successor) is skipped rather than shown
// dangling.
func (r Rich) OutTagged(scope string, from address, limit int) []TaggedEdge {
	limit = clampLimit(limit)
	var out []TaggedEdge
	start, end := OutRange(scope, from)
	lineage.Join(r.View.kv, r.ext).Iterate(start, end, func(k string, p lineage.Pair) bool {
		if !p.HasBase {
			return false
		}
		w, h := decodeEdge(p.Base)
		te := TaggedEdge{Edge: affinity.Edge{From: from, To: lastSegment(k), Weight: w, Height: h, Scope: scope}}
		if p.HasExt && p.Ext != "" {
			te.Tags = strings.Split(p.Ext, ",")
		}
		out = append(out, te)
		return len(out) >= limit
	})
	return out
}

var _ affinity.Rich = Rich{}
