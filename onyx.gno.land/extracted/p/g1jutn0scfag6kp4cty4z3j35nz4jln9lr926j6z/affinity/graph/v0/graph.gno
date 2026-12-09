// Package graph is the affinity graph: the implementation of the affinity
// package's Reader, on a lineage map, with progressive discovery, clusters
// and an incremental matching.
//
// A realm owns one *Graph, keeps it unexported, writes to it on behalf of the
// caller it verified, and hands everyone else a [View]. Any realm can run its
// own graph attached to somebody else's (NewGraph with a parent View):
// it inherits every edge instantly, adds its own in its own scopes, and has no
// power over the parent.
//
// What each part does and what it costs is in DESIGN.md, beside the affinity
// package. Live demo: the affinity realms under r/moul/affinity, and the
// example realms beside them.
package graph

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/v0"
	"gno.land/p/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/lineage/v0"
)

const (
	// MaxOut is how many edges one person may declare per scope. It bounds
	// every per-person walk below, and therefore every read and write.
	MaxOut = 64
	// HopFanout is how many of the strongest mutual ties Suggest expands at
	// each of its two hops.
	HopFanout = 16
	// MaxSuggest caps a Suggest answer.
	MaxSuggest = 20
	// MaxList caps Out and In.
	MaxList = 64
	// MatchSlots is k, the size of a match list.
	MatchSlots = 8
	// MaxBumps is how many times one person can lose a match to somebody
	// else's better proposal inside BumpWindow blocks.
	MaxBumps = 4
	// BumpWindow is the bump counter's window, in blocks.
	BumpWindow = 1000
)

// Graph is a writable affinity graph. Use [NewGraph].
type Graph struct {
	kv     *lineage.Map
	prefix string
}

// NewGraph makes a graph that may write only scopes starting with prefix
// ("" for any scope).
//
// With a nil parent the graph is a root. Otherwise parent must be a graph
// View (anything exposing KV), and mode says how it is attached: Follow for
// a live parent, Pinned for a snapshot. A foreign affinity.Reader cannot be
// a parent: layering works on rows, and only a lineage-backed graph has rows
// to layer over.
func NewGraph(prefix string, parent affinity.Reader, mode lineage.Mode) (*Graph, error) {
	if err := affinity.ValidateScope(prefix); err != nil {
		return nil, err
	}
	if parent == nil {
		return &Graph{kv: lineage.New(), prefix: prefix}, nil
	}
	src, ok := parent.(interface{ KV() lineage.Reader })
	if !ok {
		return nil, errors.New("graph: the parent must be a lineage-backed graph View")
	}
	kv, err := lineage.NewChild(src.KV(), mode)
	if err != nil {
		return nil, err
	}
	return &Graph{kv: kv, prefix: prefix}, nil
}

// View is the read-only, live handle to give other realms.
func (g *Graph) View() View { return View{kv: g.kv.View()} }

func (g *Graph) read() View { return View{kv: g.kv} }

// Prefix is the scope prefix this graph may write.
func (g *Graph) Prefix() string { return g.prefix }

// Reads, for the owning realm's convenience. Same answers as View.

func (g *Graph) Edge(scope string, from, to address) (affinity.Edge, bool) {
	return g.read().Edge(scope, from, to)
}
func (g *Graph) Out(scope string, from address, limit int) []affinity.Edge {
	return g.read().Out(scope, from, limit)
}
func (g *Graph) In(scope string, to address, limit int) []affinity.Edge {
	return g.read().In(scope, to, limit)
}
func (g *Graph) Mutual(scope string, a, b address) int { return g.read().Mutual(scope, a, b) }
func (g *Graph) Mutuals(scope string, a address) []affinity.Match {
	return g.read().Mutuals(scope, a)
}
func (g *Graph) Suggest(scope string, a address, n int) []affinity.Suggestion {
	return g.read().Suggest(scope, a, n)
}
func (g *Graph) Cluster(scope string, a address) address { return g.read().Cluster(scope, a) }
func (g *Graph) Matches(scope string, a address) []affinity.Match {
	return g.read().Matches(scope, a)
}

func (g *Graph) checkScope(scope string) error {
	if err := affinity.ValidateScope(scope); err != nil {
		return err
	}
	if !strings.HasPrefix(scope, g.prefix) {
		return errors.New("graph: this graph writes only scopes starting with " +
			strconv.Quote(g.prefix) + ", not " + strconv.Quote(scope))
	}
	return nil
}

func checkPair(from, to address) error {
	if !from.IsValid() || !to.IsValid() {
		return errors.New("graph: invalid address")
	}
	if from == to {
		return errors.New("graph: an affinity for yourself is not an edge")
	}
	return nil
}

// Set records from's affinity for to in scope, at block height. Weight 0
// removes the edge (a tombstone when a parent layer holds it). The caller is
// responsible for from being the verified caller: this package cannot see
// who is asking.
//
// One Set rewrites at most: the edge in both indexes, the mutual pair, both
// match lists and both cluster labels. Each of those walks at most MaxOut
// rows.
func (g *Graph) Set(scope string, from, to address, weight int, height int64) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	if err := checkPair(from, to); err != nil {
		return err
	}
	if err := affinity.ValidateWeight(weight); err != nil {
		return err
	}
	ek, ik := edgeKey(scope, from, to), inKey(scope, to, from)
	if weight == 0 {
		if _, err := g.kv.Delete(ek); err != nil {
			return err
		}
		if _, err := g.kv.Delete(ik); err != nil {
			return err
		}
	} else {
		if !g.kv.Has(ek) && g.outDegree(scope, from) >= MaxOut {
			return errors.New("graph: " + strconv.Itoa(MaxOut) +
				" edges already declared in this scope; remove one first")
		}
		v := encodeEdge(weight, height)
		if err := g.kv.Set(ek, v); err != nil {
			return err
		}
		if err := g.kv.Set(ik, v); err != nil {
			return err
		}
	}
	return g.afterEdge(scope, from, to)
}

// Remove is Set with weight 0.
func (g *Graph) Remove(scope string, from, to address, height int64) error {
	return g.Set(scope, from, to, 0, height)
}

func (g *Graph) outDegree(scope string, from address) int {
	n := 0
	start, end := prefixRange(outPrefix(scope, from))
	g.kv.Iterate(start, end, func(_, _ string) bool {
		n++
		return n >= MaxOut
	})
	return n
}

// afterEdge brings everything derived from the pair back in line with the
// two edges: the mutual index, the match lists, the cluster labels.
func (g *Graph) afterEdge(scope string, a, b address) error {
	mu := g.read().Mutual(scope, a, b)
	if err := g.setMutual(scope, a, b, mu); err != nil {
		return err
	}
	if err := g.setMutual(scope, b, a, mu); err != nil {
		return err
	}
	if err := g.rescoreMatch(scope, a, b, mu); err != nil {
		return err
	}
	if err := g.relabel(scope, a); err != nil {
		return err
	}
	return g.relabel(scope, b)
}

func (g *Graph) setMutual(scope string, a, b address, mu int) error {
	k := mutualKey(scope, a, b)
	if mu > 0 {
		return g.kv.Set(k, strconv.Itoa(mu))
	}
	_, err := g.kv.Delete(k)
	return err
}

// Refresh recomputes a's cluster label from its neighbours' current labels.
// Labels move only when touched, so this is how somebody whose friends
// regrouped catches up without writing an edge.
func (g *Graph) Refresh(scope string, a address) error {
	if err := g.checkScope(scope); err != nil {
		return err
	}
	return g.relabel(scope, a)
}

// relabel is one step of weighted label propagation for a: every mutual
// neighbour votes for its own label with the weight of the tie, a's current
// label gets one extra vote so a tie does not flip it, the strongest label
// wins, and a tie between labels goes to the smallest address. With no
// mutual tie at all, a is its own cluster.
func (g *Graph) relabel(scope string, a address) error {
	v := g.read()
	votes := map[address]int{}
	var labels []address
	for _, n := range v.Mutuals(scope, a) {
		l := v.Cluster(scope, n.Addr)
		if _, seen := votes[l]; !seen {
			labels = append(labels, l)
		}
		votes[l] += n.Score
	}
	if len(labels) == 0 {
		_, err := g.kv.Delete(clusterKey(scope, a))
		return err
	}
	mine := v.Cluster(scope, a)
	if _, seen := votes[mine]; !seen {
		labels = append(labels, mine)
	}
	votes[mine]++
	best := labels[0]
	for _, l := range labels[1:] {
		if votes[l] > votes[best] || (votes[l] == votes[best] && l < best) {
			best = l
		}
	}
	if best == a {
		_, err := g.kv.Delete(clusterKey(scope, a))
		return err
	}
	return g.kv.Set(clusterKey(scope, a), best.String())
}
