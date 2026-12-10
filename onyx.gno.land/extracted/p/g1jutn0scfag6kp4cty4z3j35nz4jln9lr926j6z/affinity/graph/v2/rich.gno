package graph

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/rich/v1"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
)

// The extension format: what a richer successor stores in its OWN map, beside
// a base graph it does not own. Tags are keyed exactly like the base edge row
// they qualify, so a lineage.Join pairs the two; profiles have no base row.
//
//	o/<scope>/<from>/<to> -> "<height>:<weight>|tag,tag"   per-edge context
//	p/<addr>              -> "<interest,...>\n<bio>"
//
// A tag row carries the height of the base edge it was written for, and is
// shown only while the base edge still has that height: an edge removed
// through the base directly and declared again later starts without the old
// tags, instead of picking them back up.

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

// EncodeTags is the tag row for words attached to a base edge last written at
// height with weight.
func EncodeTags(height int64, weight int, words []string) string {
	return stamp(height, weight) + "|" + strings.Join(words, ",")
}

func stamp(h int64, w int) string { return strconv.FormatInt(h, 10) + ":" + strconv.Itoa(w) }

// tagsFor decodes a tag row, keeping it only when it was written for the base
// edge as it is now: same height and same weight, so even a removal and a
// re-declaration inside one block do not pick the old tags back up unless
// they restore the very same edge.
func tagsFor(raw string, e edgeVal) []string {
	i := strings.IndexByte(raw, '|')
	if i < 0 || raw[i+1:] == "" || raw[:i] != stamp(e.h, e.w) {
		return nil
	}
	return strings.Split(raw[i+1:], ",")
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

func decodeProfile(raw string) rich.Profile {
	i := strings.Index(raw, "\n")
	if i < 0 {
		return rich.Profile{}
	}
	var p rich.Profile
	if raw[:i] != "" {
		p.Interests = strings.Split(raw[:i], ",")
	}
	p.Bio = raw[i+1:]
	return p
}

// Rich is a base graph View joined with an extension map: a rich.Reader.
// The base is read live, so every write the base receives, through whatever
// path, is visible here at once.
type Rich struct {
	View
	ext lineage.Reader
}

// Enrich joins base with ext.
func Enrich(base View, ext lineage.Reader) Rich { return Rich{View: base, ext: ext} }

// Tags is the context from attached to its edge to to. Tags qualify one
// declaration: once the base edge is rewritten through the base directly
// (removed, re-declared, or its weight changed there), its height moves and
// the old tags are no longer shown.
func (r Rich) Tags(scope string, from, to address) []string {
	e, ok := r.View.edge(scope, from, to)
	if !ok {
		return nil
	}
	raw, ok := r.ext.Get(edgeKey(scope, from, to))
	if !ok {
		return nil
	}
	return tagsFor(raw, e)
}

// Profile is a's self-description.
func (r Rich) Profile(a address) (rich.Profile, bool) {
	raw, ok := r.ext.Get(ProfileKey(a))
	if !ok {
		return rich.Profile{}, false
	}
	return decodeProfile(raw), true
}

// TaggedEdge is an edge with the context its author attached.
type TaggedEdge struct {
	affinity.Edge
	Tags []string
}

// OutTagged is from's edges with their tags, exactly Out's list (strongest
// first, at most limit, MaxList when 0 or more), so the two never show
// different people.
//
// Bounded by the base alone: it reads Out (at most MaxOut rows), then one
// extension row per edge it returns. It never walks the extension, so tag
// rows left behind by edges removed through the base directly (stale rows,
// which nothing bounds) cost nothing here; a tag whose edge was rewritten
// through the base is skipped by its height and weight.
func (r Rich) OutTagged(scope string, from address, limit int) []TaggedEdge {
	edges := r.View.Out(scope, from, limit)
	out := make([]TaggedEdge, 0, len(edges))
	for _, e := range edges {
		te := TaggedEdge{Edge: e}
		if raw, ok := r.ext.Get(edgeKey(scope, from, e.To)); ok {
			te.Tags = tagsFor(raw, edgeVal{w: e.Weight, h: e.Height})
		}
		out = append(out, te)
	}
	return out
}

var _ rich.Reader = Rich{}
