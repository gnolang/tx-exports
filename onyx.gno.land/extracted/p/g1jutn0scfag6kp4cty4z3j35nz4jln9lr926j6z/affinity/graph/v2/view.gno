package graph

import (
	"chain/runtime"
	"sort"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v2"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v2"
)

// View is a read-only affinity graph: the canonical realm's live map, one of
// its snapshots, a child layer. It implements affinity.Reader, and it is
// what NewChild takes to attach another graph. Only a Graph makes one, so it
// always knows the prefix its graph writes and whether it is a pin.
//
// It is a value type with unexported fields and no writing method, so a
// realm can hand it to anybody.
type View struct {
	kv     lineage.Reader
	pinned bool           // read off a snapshot: a child attaches as Pinned
	prefix string         // the scopes the graph behind it writes, which an heir may take over
	over   lineage.Reader // for an heir's View, the parent it was built over
	hl     int64          // half-life of suggestions and clusters; 0 means none
}

// HeirOf reports whether v is the live View of a graph built with
// Options.Heir directly over parent: the one successor a FOLLOW child of
// parent may move to (Graph.Reparent), and what a paused realm checks before
// it registers a View as its heir's. It compares the very layer the heir
// reads through, so an heir over a copy, a snapshot or another graph with
// the same rows is not one.
func (v View) HeirOf(parent View) bool { return v.heirOf(parent.kv) }

func (v View) heirOf(parent lineage.Reader) bool {
	if v.kv == nil || v.pinned || v.over == nil || parent == nil {
		return false
	}
	return v.over == parent
}

func (v View) edge(scope string, from, to address) (edgeVal, bool) {
	raw, ok := v.kv.Get(edgeKey(scope, from, to))
	if !ok {
		return edgeVal{}, false
	}
	return decodeEdge(raw), true
}

func (v View) person(scope string, a address) person {
	raw, ok := v.kv.Get(personKey(scope, a))
	if !ok {
		return person{}
	}
	return decodePerson(raw)
}

// Edge is from's declared affinity for to.
func (v View) Edge(scope string, from, to address) (affinity.Edge, bool) {
	e, ok := v.edge(scope, from, to)
	if !ok {
		return affinity.Edge{}, false
	}
	return affinity.Edge{From: from, To: to, Weight: e.w, Height: e.h, Scope: scope}, true
}

func (v View) weight(scope string, from, to address) int {
	e, _ := v.edge(scope, from, to)
	return e.w
}

// Out is what from declared, strongest first, at most limit (MaxList when
// limit is 0 or more than MaxList).
func (v View) Out(scope string, from address, limit int) []affinity.Edge {
	limit = clampLimit(limit)
	var out []affinity.Edge
	start, end := prefixRange(outPrefix(scope, from))
	v.kv.Iterate(start, end, func(k, raw string) bool {
		e := decodeEdge(raw)
		out = append(out, affinity.Edge{From: from, To: lastSegment(k), Weight: e.w, Height: e.h, Scope: scope})
		return len(out) >= MaxOut
	})
	sort.Sort(byWeight(out))
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

// In is what others declared about to, in address order, starting after the
// address after ("" for the start), at most limit (MaxList when limit is 0
// or more than MaxList). Pass the last From of a page as the next after to
// read them all. Not ranked: anyone can add an in-edge to anyone, so ranking
// would mean reading all of them.
func (v View) In(scope string, to, after address, limit int) []affinity.Edge {
	limit = clampLimit(limit)
	var out []affinity.Edge
	start, end := prefixRange(inPrefix(scope, to))
	if after != "" {
		start = inPrefix(scope, to) + after.String() + "\x00"
	}
	v.kv.Iterate(start, end, func(k, raw string) bool {
		e := decodeEdge(raw)
		out = append(out, affinity.Edge{From: lastSegment(k), To: to, Weight: e.w, Height: e.h, Scope: scope})
		return len(out) >= limit
	})
	return out
}

// Mutual is MutualOf(w(a,b), w(b,a)): one read, since a's edge row carries
// b's weight.
func (v View) Mutual(scope string, a, b address) int {
	e, ok := v.edge(scope, a, b)
	if !ok {
		return 0
	}
	return e.mutual()
}

// Mutuals is everyone a has a mutual tie with, strongest first, at most
// limit (MaxList when 0 or more): a scan of a's own edges, so at most MaxOut
// rows.
func (v View) Mutuals(scope string, a address, limit int) []affinity.Match {
	out := v.mutuals(scope, a)
	if limit = clampLimit(limit); len(out) > limit {
		out = out[:limit]
	}
	return out
}

func (v View) mutuals(scope string, a address) []affinity.Match {
	var out []affinity.Match
	start, end := prefixRange(outPrefix(scope, a))
	n := 0
	v.kv.Iterate(start, end, func(k, raw string) bool {
		n++
		if mu := decodeEdge(raw).mutual(); mu > 0 {
			out = append(out, affinity.Match{Addr: lastSegment(k), Score: mu})
		}
		return n >= MaxOut
	})
	sort.Sort(byScore(out))
	return out
}

// mutualsAt is mutuals with every tie decayed to block now, scores scaled by
// 100 (0..10000), strongest first; a tie decayed to nothing is left out.
func (v View) mutualsAt(scope string, a address, now int64) []affinity.Match {
	var out []affinity.Match
	start, end := prefixRange(outPrefix(scope, a))
	n := 0
	v.kv.Iterate(start, end, func(k, raw string) bool {
		n++
		if mu := decodeEdge(raw).mutualAt(now, v.hl); mu > 0 {
			out = append(out, affinity.Match{Addr: lastSegment(k), Score: mu})
		}
		return n >= MaxOut
	})
	sort.Sort(byScore(out))
	return out
}

// Suggest ranks people two mutual hops from a, at the current block height
// (SuggestAt).
func (v View) Suggest(scope string, a address, n int) []affinity.Suggestion {
	return v.SuggestAt(scope, a, n, runtime.ChainHeight())
}

// SuggestAt ranks people two mutual hops from a, with every tie decayed to
// block now.
//
// score(c) = sum over shared b of Mutual(a,b) * Mutual(b,c) / 100, expanding
// only a's HopFanout strongest ties and, from each, that person's HopFanout
// strongest. Excluded: a, anyone a declared anything about (positive or
// negative), and anyone who keeps a away. At most n (MaxSuggest when n is 0
// or more than MaxSuggest).
//
// The bound is the point: at most HopFanout*HopFanout candidates are scored,
// reading at most 1+HopFanout edge ranges of MaxOut rows each, whatever the
// graph's size, so the answer costs the same for the first user and the
// millionth.
func (v View) SuggestAt(scope string, a address, n int, now int64) []affinity.Suggestion {
	return v.suggest(scope, a, n, now, rankPlain)
}

// The ranking modes the quality harness compares (quality_test.gno).
const (
	rankPlain = iota // sum of products of the two ties
	rankShare        // each middle person's ties share one unit: divided by their tie count
)

func (v View) suggest(scope string, a address, n int, now int64, mode int) []affinity.Suggestion {
	if n <= 0 || n > MaxSuggest {
		n = MaxSuggest
	}
	known := map[address]bool{a: true}
	var hop1 []affinity.Match
	start, end := prefixRange(outPrefix(scope, a))
	rows := 0
	v.kv.Iterate(start, end, func(k, raw string) bool {
		rows++
		b := lastSegment(k)
		known[b] = true
		if mu := decodeEdge(raw).mutualAt(now, v.hl); mu > 0 {
			hop1 = append(hop1, affinity.Match{Addr: b, Score: mu})
		}
		return rows >= MaxOut
	})
	sort.Sort(byScore(hop1))
	if len(hop1) > HopFanout {
		hop1 = hop1[:HopFanout]
	}

	// Ties are on the x100 scale of mutualAt, so a product is x10^4: the
	// products are summed and ranked whole, and divided by 10^6 only for the
	// Score shown, which is Mutual*Mutual/100 summed when nothing decayed.
	// Dividing each term first rounded every aged tie to 0 (loop-2 review).
	score := map[address]int64{}
	via := map[address]int{}
	var order []address // first-seen order, sorted below: maps are never a sort
	for _, b := range hop1 {
		hop2 := v.mutualsAt(scope, b.Addr, now)
		deg := int64(len(hop2))
		if len(hop2) > HopFanout {
			hop2 = hop2[:HopFanout]
		}
		for _, c := range hop2 {
			if known[c.Addr] {
				continue
			}
			if _, seen := via[c.Addr]; !seen {
				order = append(order, c.Addr)
			}
			term := int64(b.Score) * int64(c.Score)
			if mode == rankShare {
				term = term * HopFanout / deg
			}
			score[c.Addr] += term
			via[c.Addr]++
		}
	}
	out := make([]ranked, 0, len(order))
	for _, c := range order {
		out = append(out, ranked{affinity.Suggestion{Addr: c, Score: int(score[c] / 1000000), Via: via[c]}, score[c]})
	}
	sort.Sort(byRaw(out))
	res := make([]affinity.Suggestion, 0, n)
	for _, s := range out {
		if len(res) >= n {
			break
		}
		if v.weight(scope, s.Addr, a) < 0 {
			continue // they keep a away
		}
		res = append(res, s.Suggestion)
	}
	return res
}

// ranked is a suggestion with the unrounded score it is ranked by.
type ranked struct {
	affinity.Suggestion
	raw int64
}

type byRaw []ranked

func (s byRaw) Len() int      { return len(s) }
func (s byRaw) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byRaw) Less(i, j int) bool {
	if s[i].raw != s[j].raw {
		return s[i].raw > s[j].raw
	}
	if s[i].Via != s[j].Via {
		return s[i].Via > s[j].Via
	}
	return s[i].Addr < s[j].Addr
}

// Cluster is a's community label, a's own address until a modularity move
// has given it another.
func (v View) Cluster(scope string, a address) address {
	if raw, ok := v.kv.Get(personKey(scope, a)); ok {
		if l := labelOf(raw); l != "" {
			return l
		}
	}
	return a
}

// Matches is a's match list, strongest first, at most limit (MatchSlots,
// the whole list, when 0 or more).
func (v View) Matches(scope string, a address, limit int) []affinity.Match {
	list := v.person(scope, a).list
	if limit > 0 && len(list) > limit {
		list = list[:limit]
	}
	return list
}

func clampLimit(limit int) int {
	if limit <= 0 || limit > MaxList {
		return MaxList
	}
	return limit
}

// Every order below is total: ties fall back to the address, so a Render
// built on it never reshuffles between two identical calls.

type byWeight []affinity.Edge

func (s byWeight) Len() int      { return len(s) }
func (s byWeight) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byWeight) Less(i, j int) bool {
	if s[i].Weight != s[j].Weight {
		return s[i].Weight > s[j].Weight
	}
	return s[i].To < s[j].To
}

type byScore []affinity.Match

func (s byScore) Len() int      { return len(s) }
func (s byScore) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s byScore) Less(i, j int) bool {
	if s[i].Score != s[j].Score {
		return s[i].Score > s[j].Score
	}
	return s[i].Addr < s[j].Addr
}
