package graph

import (
	"sort"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
)

// View is a read-only affinity graph over any lineage Reader: the canonical
// realm's live map, one of its snapshots, a child layer. It implements
// affinity.Reader and adds KV, which is what lets another graph attach to it.
//
// It is a value type with one unexported field and no writing method, so a
// realm can hand it to anybody.
type View struct {
	kv lineage.Reader
}

// ViewOf reads a graph out of kv.
func ViewOf(kv lineage.Reader) View { return View{kv: kv} }

// KV is the raw store under the graph, for attaching a child graph or
// pinning it. Read-only, like everything else here.
func (v View) KV() lineage.Reader { return v.kv }

// Edge is from's declared affinity for to.
func (v View) Edge(scope string, from, to address) (affinity.Edge, bool) {
	raw, ok := v.kv.Get(edgeKey(scope, from, to))
	if !ok {
		return affinity.Edge{}, false
	}
	w, h := decodeEdge(raw)
	return affinity.Edge{From: from, To: to, Weight: w, Height: h, Scope: scope}, true
}

func (v View) weight(scope string, from, to address) int {
	e, _ := v.Edge(scope, from, to)
	return e.Weight
}

// Out is what from declared, strongest first, at most limit (capped at
// MaxList).
func (v View) Out(scope string, from address, limit int) []affinity.Edge {
	limit = clampLimit(limit)
	var out []affinity.Edge
	start, end := prefixRange(outPrefix(scope, from))
	v.kv.Iterate(start, end, func(k, raw string) bool {
		w, h := decodeEdge(raw)
		out = append(out, affinity.Edge{From: from, To: lastSegment(k), Weight: w, Height: h, Scope: scope})
		return len(out) >= 2*MaxOut
	})
	sort.Sort(byWeight(out))
	if len(out) > limit {
		out = out[:limit]
	}
	return out
}

// In is what others declared about to, in address order, at most limit
// (capped at MaxList). Not ranked: anyone can add an in-edge to anyone, so
// ranking would mean reading all of them.
func (v View) In(scope string, to address, limit int) []affinity.Edge {
	limit = clampLimit(limit)
	var out []affinity.Edge
	start, end := prefixRange(inPrefix(scope, to))
	v.kv.Iterate(start, end, func(k, raw string) bool {
		w, h := decodeEdge(raw)
		out = append(out, affinity.Edge{From: lastSegment(k), To: to, Weight: w, Height: h, Scope: scope})
		return len(out) >= limit
	})
	return out
}

// Mutual is MutualOf(w(a,b), w(b,a)), read from the edges themselves.
func (v View) Mutual(scope string, a, b address) int {
	return affinity.MutualOf(v.weight(scope, a, b), v.weight(scope, b, a))
}

// Mutuals is everyone a has a mutual tie with, strongest first, read from
// the maintained index. Bounded by a's out-degree.
func (v View) Mutuals(scope string, a address) []affinity.Match {
	var out []affinity.Match
	start, end := prefixRange(mutualPrefix(scope, a))
	v.kv.Iterate(start, end, func(k, raw string) bool {
		out = append(out, affinity.Match{Addr: lastSegment(k), Score: atoi(raw)})
		return len(out) >= 2*MaxOut
	})
	sort.Sort(byScore(out))
	return out
}

// Suggest ranks people two mutual hops from a.
//
// score(c) = sum over shared b of Mutual(a,b) * Mutual(b,c) / 100, expanding
// only a's HopFanout strongest ties and, from each, that person's HopFanout
// strongest. Excluded: a, anyone a declared anything about (positive or
// negative), and anyone who keeps a away. At most n (capped at MaxSuggest).
//
// The bound is the point: at most HopFanout*HopFanout candidates are scored,
// whatever the graph's size, so the answer costs the same for the first user
// and the millionth.
func (v View) Suggest(scope string, a address, n int) []affinity.Suggestion {
	if n <= 0 {
		return nil
	}
	if n > MaxSuggest {
		n = MaxSuggest
	}
	known := map[address]bool{a: true}
	start, end := prefixRange(outPrefix(scope, a))
	v.kv.Iterate(start, end, func(k, _ string) bool {
		known[lastSegment(k)] = true
		return len(known) > 2*MaxOut
	})

	score := map[address]int{}
	via := map[address]int{}
	var order []address // first-seen order, sorted below: maps are never a sort
	hop1 := v.Mutuals(scope, a)
	if len(hop1) > HopFanout {
		hop1 = hop1[:HopFanout]
	}
	for _, b := range hop1 {
		hop2 := v.Mutuals(scope, b.Addr)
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
			score[c.Addr] += b.Score * c.Score / 100
			via[c.Addr]++
		}
	}
	out := make([]affinity.Suggestion, 0, len(order))
	for _, c := range order {
		out = append(out, affinity.Suggestion{Addr: c, Score: score[c], Via: via[c]})
	}
	sort.Sort(bySuggestion(out))
	res := make([]affinity.Suggestion, 0, n)
	for _, s := range out {
		if len(res) >= n {
			break
		}
		if v.weight(scope, s.Addr, a) < 0 {
			continue // they keep a away
		}
		res = append(res, s)
	}
	return res
}

// Cluster is a's community label, a's own address until label propagation
// has given it another.
func (v View) Cluster(scope string, a address) address {
	if raw, ok := v.kv.Get(clusterKey(scope, a)); ok {
		return address(raw)
	}
	return a
}

// Matches is a's match list, strongest first.
func (v View) Matches(scope string, a address) []affinity.Match {
	return v.slots(scope, a).list
}

func (v View) slots(scope string, a address) slots {
	raw, ok := v.kv.Get(matchKey(scope, a))
	if !ok {
		return slots{}
	}
	return decodeSlots(raw)
}

func clampLimit(limit int) int {
	if limit <= 0 || limit > MaxList {
		return MaxList
	}
	return limit
}

func atoi(s string) int {
	n := 0
	neg := false
	for i := 0; i < len(s); i++ {
		if i == 0 && s[i] == '-' {
			neg = true
			continue
		}
		if s[i] < '0' || s[i] > '9' {
			return 0
		}
		n = n*10 + int(s[i]-'0')
	}
	if neg {
		return -n
	}
	return n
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

type bySuggestion []affinity.Suggestion

func (s bySuggestion) Len() int      { return len(s) }
func (s bySuggestion) Swap(i, j int) { s[i], s[j] = s[j], s[i] }
func (s bySuggestion) Less(i, j int) bool {
	if s[i].Score != s[j].Score {
		return s[i].Score > s[j].Score
	}
	if s[i].Via != s[j].Via {
		return s[i].Via > s[j].Via
	}
	return s[i].Addr < s[j].Addr
}
