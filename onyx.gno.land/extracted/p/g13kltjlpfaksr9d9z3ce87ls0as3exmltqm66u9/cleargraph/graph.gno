// Package cleargraph implements a deterministic, overflow-safe multilateral
// debt clearing engine for Gno.land.
//
// In an obligation graph, a directed edge (u -> v, w) means participant u owes
// participant v a positive amount w. Whenever a directed cycle exists
// (v0 -> v1 -> ... -> v_{k-1} -> v0), reducing every edge in the cycle by the
// cycle bottleneck b = min_i w(v_i, v_{(i+1)%k}) eliminates k * b units of
// gross debt while leaving every participant's net position (incoming - outgoing)
// mathematically unchanged.
package cleargraph

import (
	"errors"
	"math"
	"sort"
	"strings"
)

var (
	ErrEmptyNode      = errors.New("cleargraph: empty node identifier")
	ErrSelfLoop       = errors.New("cleargraph: self-loop obligation not allowed")
	ErrNonPositiveAmt = errors.New("cleargraph: amount must be positive")
	ErrOverflow       = errors.New("cleargraph: int64 arithmetic overflow")
	ErrInvalidCycle   = errors.New("cleargraph: invalid cycle")
	ErrMissingEdge    = errors.New("cleargraph: cycle references missing or zero edge")
)

const (
	DefaultMaxDepth  = 8
	HardMaxDepth     = 10
	DefaultMaxCycles = 10
	HardMaxCycles    = 25
	DefaultMaxSteps  = 4096
)

// Graph is a deterministic directed weighted obligation graph.
type Graph struct {
	edges map[string]map[string]int64
	nodes map[string]struct{}
}

// Cycle describes a canonical simple directed cycle in an obligation graph.
type Cycle struct {
	Nodes          []string
	Bottleneck     int64
	LiquiditySaved int64
}

// ClearingStep records one atomic multilateral cycle cancellation.
type ClearingStep struct {
	Nodes          []string
	Bottleneck     int64
	LiquiditySaved int64
}

// ClearingReport summarizes a multi-cycle clearing run.
type ClearingReport struct {
	Steps               []ClearingStep
	TotalBottleneck     int64
	TotalLiquiditySaved int64
	GrossDebtBefore     int64
	GrossDebtAfter      int64
	ReductionBps        int64
}

// New creates an empty obligation graph.
func New() *Graph {
	return &Graph{
		edges: make(map[string]map[string]int64),
		nodes: make(map[string]struct{}),
	}
}

// AddEdge adds a positive obligation amount from debtor `from` to creditor `to`.
// Parallel obligations between the same ordered pair are aggregated safely.
func (g *Graph) AddEdge(from, to string, amount int64) error {
	if from == "" || to == "" {
		return ErrEmptyNode
	}
	if from == to {
		return ErrSelfLoop
	}
	if amount <= 0 {
		return ErrNonPositiveAmt
	}

	adj, ok := g.edges[from]
	if !ok {
		adj = make(map[string]int64)
		g.edges[from] = adj
	}
	cur := adj[to]
	if math.MaxInt64-cur < amount {
		return ErrOverflow
	}
	adj[to] = cur + amount
	g.nodes[from] = struct{}{}
	g.nodes[to] = struct{}{}
	return nil
}

// Weight returns the aggregated obligation amount owed by `from` to `to`.
func (g *Graph) Weight(from, to string) int64 {
	if adj, ok := g.edges[from]; ok {
		return adj[to]
	}
	return 0
}

// Nodes returns all participant identifiers sorted lexicographically.
func (g *Graph) Nodes() []string {
	out := make([]string, 0, len(g.nodes))
	for n := range g.nodes {
		out = append(out, n)
	}
	sort.Strings(out)
	return out
}

// Neighbors returns sorted outgoing neighbors with positive obligation weight.
func (g *Graph) Neighbors(from string) []string {
	adj, ok := g.edges[from]
	if !ok || len(adj) == 0 {
		return nil
	}
	out := make([]string, 0, len(adj))
	for to, w := range adj {
		if w > 0 {
			out = append(out, to)
		}
	}
	sort.Strings(out)
	return out
}

// EdgeCount returns the number of active directed edges with positive weight.
func (g *Graph) EdgeCount() int {
	count := 0
	for _, adj := range g.edges {
		for _, w := range adj {
			if w > 0 {
				count++
			}
		}
	}
	return count
}

// GrossDebt returns the sum of all positive obligation weights in the graph.
func (g *Graph) GrossDebt() (int64, error) {
	var total int64
	for _, from := range g.Nodes() {
		for _, to := range g.Neighbors(from) {
			w := g.edges[from][to]
			if math.MaxInt64-total < w {
				return 0, ErrOverflow
			}
			total += w
		}
	}
	return total, nil
}

// NetPosition returns (total owed to node) - (total node owes).
// Positive values indicate a net creditor; negative values indicate a net debtor.
func (g *Graph) NetPosition(node string) (int64, error) {
	var incoming, outgoing int64
	for _, from := range g.Nodes() {
		for _, to := range g.Neighbors(from) {
			w := g.edges[from][to]
			if to == node {
				if math.MaxInt64-incoming < w {
					return 0, ErrOverflow
				}
				incoming += w
			}
			if from == node {
				if math.MaxInt64-outgoing < w {
					return 0, ErrOverflow
				}
				outgoing += w
			}
		}
	}
	return incoming - outgoing, nil
}

// AllNetPositions returns the net position of every node in the graph.
func (g *Graph) AllNetPositions() (map[string]int64, error) {
	incoming := make(map[string]int64, len(g.nodes))
	outgoing := make(map[string]int64, len(g.nodes))

	for _, from := range g.Nodes() {
		for _, to := range g.Neighbors(from) {
			w := g.edges[from][to]
			if math.MaxInt64-outgoing[from] < w {
				return nil, ErrOverflow
			}
			outgoing[from] += w
			if math.MaxInt64-incoming[to] < w {
				return nil, ErrOverflow
			}
			incoming[to] += w
		}
	}

	net := make(map[string]int64, len(g.nodes))
	for _, n := range g.Nodes() {
		net[n] = incoming[n] - outgoing[n]
	}
	return net, nil
}

// Clone creates an independent deep copy of the graph.
func (g *Graph) Clone() *Graph {
	cp := New()
	for _, from := range g.Nodes() {
		cp.nodes[from] = struct{}{}
		for _, to := range g.Neighbors(from) {
			_ = cp.AddEdge(from, to, g.edges[from][to])
		}
	}
	return cp
}

// VerifyConservation checks that every participant's net position is identical
// before and after a clearing operation.
func VerifyConservation(before, after map[string]int64) bool {
	for k, v := range before {
		if after[k] != v {
			return false
		}
	}
	for k, v := range after {
		if before[k] != v {
			return false
		}
	}
	return true
}

func safeMulInt64(a, b int64) (int64, error) {
	if a == 0 || b == 0 {
		return 0, nil
	}
	if a < 0 || b < 0 {
		return 0, ErrOverflow
	}
	if a > math.MaxInt64/b {
		return 0, ErrOverflow
	}
	return a * b, nil
}

func cycleKey(nodes []string) string {
	return strings.Join(nodes, "->")
}
