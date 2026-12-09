// Package affinity is the canonical affinity graph, second generation: the
// RICHER successor that never takes over.
//
// The first generation keeps running and keeps owning every edge. This realm
// owns only what the first one lacks, per-edge context tags and a per-person
// profile, in its own lineage map keyed like the first one's rows, and writes
// every base field THROUGH to it: the first generation registered this realm
// with AllowExtension, so a Set here is a Set there, attributed to the
// signer. Every consumer of the first generation sees the edge at once,
// whether or not it has ever heard of this one.
//
// Reader() is an affinity.Rich: the first generation's live graph joined with
// this realm's fields. A consumer of the plain affinity.Reader takes it
// unchanged; one that knows about Rich gets the tags and profiles too.
package affinity

import (
	"strings"

	abi "gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/graph/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
	v1 "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v1"
)

// ext holds what the first generation does not: tags and profiles.
var ext = lineage.New()

// user is the wallet that called us. Only a wallet: the first generation
// attributes a forwarded write to the transaction's signer, which is only
// guaranteed to be our caller when nothing stands between them. A realm
// calling this one is refused, so no realm can make a user write here, or
// there, without that user calling this realm themselves.
func user(cur realm) address {
	if !cur.IsCurrent() {
		panic("spoofed realm: cur is not the live crossing frame")
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call affinity/v2 straight from a wallet: it writes to v1 as the signer, so no realm may stand in between")
	}
	return prev.Address()
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Set declares the caller's affinity for to in v1, and attaches tags (comma
// separated, a-z 0-9 -, at most graph.MaxTags) here. Zero removes the edge
// and its tags.
func Set(cur realm, to address, scope string, weight int, tags string) {
	from := user(cur)
	words, err := graph.ParseWords(tags, graph.MaxTags, graph.MaxTagLen)
	must(err)
	v1.ExtSet(cross(cur), to, scope, weight)

	k := graph.EdgeKey(scope, from, to)
	if weight == 0 || len(words) == 0 {
		_, err := ext.Delete(k)
		must(err)
		return
	}
	must(ext.Set(k, strings.Join(words, ",")))
}

// Remove withdraws the caller's affinity for to, in v1, and its tags here.
func Remove(cur realm, to address, scope string) {
	Set(cur, to, scope, 0, "")
}

// Propose asks v1 to match the caller with to.
func Propose(cur realm, to address, scope string) {
	user(cur)
	v1.ExtPropose(cross(cur), to, scope)
}

// Unmatch dissolves the caller's match with other, in v1.
func Unmatch(cur realm, other address, scope string) {
	user(cur)
	v1.ExtUnmatch(cross(cur), other, scope)
}

// SetProfile stores the caller's interests (comma separated, a-z 0-9 -, at
// most graph.MaxInterests) and a short bio (graph.MaxBio bytes, any text,
// escaped wherever it is shown).
func SetProfile(cur realm, interests, bio string) {
	who := user(cur)
	raw, err := graph.EncodeProfile(interests, bio)
	must(err)
	must(ext.Set(graph.ProfileKey(who), raw))
}

// ClearProfile deletes the caller's profile, returning its storage deposit.
func ClearProfile(cur realm) {
	_, err := ext.Delete(graph.ProfileKey(user(cur)))
	must(err)
}

// Reader is v1's live graph joined with this realm's fields.
func Reader() abi.Rich { return rich() }

func rich() graph.Rich {
	return graph.Enrich(v1.Reader().(graph.View), ext.View())
}

// Rows is how many rows this realm stores itself: tags and profiles only.
func Rows() int { return ext.LocalSize() }
