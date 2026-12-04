package flow

import "math/bits"

const (
	maxInt64 = int64(^uint64(0) >> 1)
	minInt64 = -maxInt64 - 1
)

// Edge represents a directed obligation: From owes To the given positive Amount.
type Edge struct {
	ID     uint64
	From   string
	To     string
	Amount int64
}

// Cycle records a single canceled multilateral obligation ring.
type Cycle struct {
	EdgeIDs    []uint64
	Nodes      []string
	Bottleneck int64 // Exact amount subtracted from every edge in the cycle
	ClearedSum int64 // Bottleneck * len(EdgeIDs) total gross debt eliminated with 0 cash
}

// Result summarizes deterministic cycle-canceling netting over an obligation graph.
type Result struct {
	GrossBefore    int64
	TotalCleared   int64 // Total gross obligation volume eliminated with 0 liquidity
	ResidualAfter  int64
	CompressionBps int64 // TotalCleared * 10000 / GrossBefore
	Cycles         []Cycle
	ResidualEdges  []Edge
}

// NettingResult aliases Result for caller compatibility.
type NettingResult = Result

func mulDiv128(a, b, d uint64) uint64 {
	if d == 0 {
		return 0
	}
	hi, lo := bits.Mul64(a, b)
	if hi >= d {
		return ^uint64(0)
	}
	q, _ := bits.Div64(hi, lo, d)
	return q
}

func satAdd64(a, b int64) int64 {
	if b > 0 && a > maxInt64-b {
		return maxInt64
	}
	if b < 0 && a < minInt64-b {
		return minInt64
	}
	return a + b
}

func satMul64(a, b int64) int64 {
	if a == 0 || b == 0 {
		return 0
	}
	if a > 0 && b > 0 {
		if a > maxInt64/b {
			return maxInt64
		}
		return a * b
	}
	if a < 0 && b < 0 {
		if a == minInt64 || b == minInt64 || (-a) > maxInt64/(-b) {
			return maxInt64
		}
		return a * b
	}
	if a == minInt64 || b == minInt64 {
		return minInt64
	}
	ua, ub := a, b
	if ua < 0 {
		ua = -ua
	} else {
		ub = -ub
	}
	if ua > maxInt64/ub {
		return minInt64
	}
	return a * b
}

// CancelCycles iteratively finds and cancels all directed cycles in the obligation graph
// until the residual graph is a cycle-free DAG.
//
// Conservation theorem: For every node v, NetPosition(v) = In(v) - Out(v) is strictly
// invariant before and after CancelCycles because each cycle subtracts the exact same
// bottleneck weight from one incoming and one outgoing edge of every node in the ring.
func CancelCycles(input []Edge) Result {
	edges := make([]Edge, 0, len(input))
	var gross int64
	for _, e := range input {
		if e.Amount > 0 && e.From != "" && e.To != "" && e.From != e.To {
			edges = append(edges, e)
			gross = satAdd64(gross, e.Amount)
		}
	}

	var cycles []Cycle
	var totalCleared int64

	// Deterministic bound on iterations prevents pathological gas loops.
	for iter := 0; iter < 128; iter++ {
		cycIdx := findDirectedCycle(edges)
		if len(cycIdx) == 0 {
			break
		}
		bottleneck := edges[cycIdx[0]].Amount
		for _, idx := range cycIdx[1:] {
			if edges[idx].Amount < bottleneck {
				bottleneck = edges[idx].Amount
			}
		}
		if bottleneck <= 0 {
			break
		}

		eids := make([]uint64, len(cycIdx))
		nodes := make([]string, len(cycIdx))
		for k, idx := range cycIdx {
			eids[k] = edges[idx].ID
			nodes[k] = edges[idx].From
			edges[idx].Amount -= bottleneck
		}
		cleared := satMul64(bottleneck, int64(len(cycIdx)))
		totalCleared = satAdd64(totalCleared, cleared)
		cycles = append(cycles, Cycle{
			EdgeIDs:    eids,
			Nodes:      nodes,
			Bottleneck: bottleneck,
			ClearedSum: cleared,
		})
	}

	residual := make([]Edge, 0, len(edges))
	var remSum int64
	for _, e := range edges {
		if e.Amount > 0 {
			residual = append(residual, e)
			remSum = satAdd64(remSum, e.Amount)
		}
	}

	var compBps int64
	if gross > 0 && totalCleared > 0 {
		raw := mulDiv128(uint64(totalCleared), 10_000, uint64(gross))
		if raw > 10_000 {
			raw = 10_000
		}
		compBps = int64(raw)
	}

	return Result{
		GrossBefore:    gross,
		TotalCleared:   totalCleared,
		ResidualAfter:  remSum,
		CompressionBps: compBps,
		Cycles:         cycles,
		ResidualEdges:  residual,
	}
}

// FindFirstCycle inspects edges with Amount > 0 in deterministic insertion order
// using 3-color DFS and returns a fresh slice of indices into edges forming the first
// directed cycle [e_0, e_1, ..., e_{k-1}] where edges[e_i].To == edges[e_{(i+1)%k}].From,
// along with bottleneck = min_i edges[e_i].Amount and found = true.
// Returns nil, 0, false if no directed cycle with Amount > 0 exists.
func FindFirstCycle(edges []Edge) (edgeIndices []int, bottleneck int64, found bool) {
	cyc := findDirectedCycle(edges)
	if len(cyc) == 0 {
		return nil, 0, false
	}
	b := edges[cyc[0]].Amount
	for _, idx := range cyc[1:] {
		if edges[idx].Amount < b {
			b = edges[idx].Amount
		}
	}
	if b <= 0 {
		return nil, 0, false
	}
	out := make([]int, len(cyc))
	copy(out, cyc)
	return out, b, true
}

// findDirectedCycle runs deterministic DFS over positive-weight edges in input order
// and returns the slice of edge indices forming the first detected directed cycle.
func findDirectedCycle(edges []Edge) []int {
	// Build deterministic adjacency list: node -> []edgeIndex, plus ordered node list.
	adj := make(map[string][]int)
	var nodes []string
	seenNode := make(map[string]bool)

	for i, e := range edges {
		if e.Amount <= 0 || e.From == "" || e.To == "" || e.From == e.To {
			continue
		}
		if !seenNode[e.From] {
			seenNode[e.From] = true
			nodes = append(nodes, e.From)
		}
		if !seenNode[e.To] {
			seenNode[e.To] = true
			nodes = append(nodes, e.To)
		}
		adj[e.From] = append(adj[e.From], i)
	}

	// state: 0 = unvisited, 1 = on recursion stack, 2 = finished
	state := make(map[string]uint8, len(nodes))
	stackNodes := make([]string, 0, len(nodes))
	stackEdges := make([]int, 0, len(nodes))

	var dfs func(u string) []int
	dfs = func(u string) []int {
		state[u] = 1
		stackNodes = append(stackNodes, u)
		for _, ei := range adj[u] {
			v := edges[ei].To
			if state[v] == 1 {
				// Back-edge found! Slice cycle from v's position on stack.
				startPos := -1
				for pos, sn := range stackNodes {
					if sn == v {
						startPos = pos
						break
					}
				}
				if startPos >= 0 {
					cyc := make([]int, 0, len(stackNodes)-startPos)
					for k := startPos; k < len(stackEdges); k++ {
						cyc = append(cyc, stackEdges[k])
					}
					cyc = append(cyc, ei)
					return cyc
				}
			} else if state[v] == 0 {
				stackEdges = append(stackEdges, ei)
				if cyc := dfs(v); len(cyc) > 0 {
					return cyc
				}
				stackEdges = stackEdges[:len(stackEdges)-1]
			}
		}
		stackNodes = stackNodes[:len(stackNodes)-1]
		state[u] = 2
		return nil
	}

	for _, u := range nodes {
		if state[u] == 0 {
			if cyc := dfs(u); len(cyc) > 0 {
				return cyc
			}
		}
	}
	return nil
}

// NetPositions computes In(v) - Out(v) for every node (used to assert strict conservation).
func NetPositions(edges []Edge) map[string]int64 {
	net := make(map[string]int64)
	for _, e := range edges {
		if e.Amount <= 0 {
			continue
		}
		net[e.From] -= e.Amount
		net[e.To] += e.Amount
	}
	return net
}
