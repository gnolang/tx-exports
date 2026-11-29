// Package ringnet implements a pure, zero-state, deterministic multilateral
// obligation cycle-clearing engine using strictly 64-bit integer arithmetic.
//
// Inspired by WIR Bank, Sardex, and CLS continuous linked settlement, ringnet
// identifies elementary directed debt cycles in a clearing graph and cancels
// each cycle's minimum bottleneck amount atomically while mathematically
// proving exact per-participant net-position conservation:
//
//	net_after[v] == net_before[v]   for every participant v, to the exact ugnot.
//
// Zero floats, zero persistent state, polynomial worst-case runtime per round.
package ringnet

import "sort"

const (
	StatusPendingDebtor = "pending_debtor"
	StatusActive        = "active"
	StatusCleared       = "cleared"
	StatusSettled       = "settled"
	StatusCancelled     = "cancelled"

	DefaultMaxDepth  = 12
	DefaultMaxRounds = 64

	maxInt64 = int64(9223372036854775807)
	minInt64 = int64(-9223372036854775808)
)

// Edge represents a single directed debt obligation: From (debtor) owes To (creditor) Amount ugnot.
type Edge struct {
	ID     uint64
	From   string
	To     string
	Amount int64
	Memo   string
	Status string
}

// CycleMatch records one elementary directed cycle cancelled during clearing.
type CycleMatch struct {
	EdgeIDs      []uint64 // ordered obligation edge IDs around the cycle
	Nodes        []string // closed vertex walk [v0, v1, ..., vk, v0]
	Bottleneck   int64    // minimum edge amount subtracted from every edge in the cycle
	GrossCleared int64    // Bottleneck * len(EdgeIDs) total obligation volume eliminated
}

// ClearingResult summarizes all cycles cancelled across an execution of ClearAllCycles.
type ClearingResult struct {
	Cycles                []CycleMatch
	TotalGrossCleared     int64
	EdgesFullyCleared     int
	EdgesPartiallyReduced int
	Conserved             bool
	MaxNetDrift           int64
}

// ClearingStats summarizes liquidity efficiency metrics in integer basis points (0..10000).
type ClearingStats struct {
	GrossRegistered      int64
	GrossCleared         int64
	CashSettled          int64
	OpenResidual         int64
	LiquiditySavedBps    int64 // grossCleared * 10000 / (grossCleared + cashSettled)
	ClearRatioOfGrossBps int64 // grossCleared * 10000 / grossRegistered
}

// isActiveEdge returns true when e participates in clearing and active net balances.
func isActiveEdge(e Edge) bool {
	if e.Amount <= 0 || e.From == "" || e.To == "" {
		return false
	}
	return e.Status == "" || e.Status == StatusActive
}

func safeAddInt64(a, b int64) (int64, bool) {
	if b > 0 && a > maxInt64-b {
		return 0, false
	}
	if b < 0 && a < minInt64-b {
		return 0, false
	}
	return a + b, true
}

func safeSubInt64(a, b int64) (int64, bool) {
	if b < 0 && a > maxInt64+b {
		return 0, false
	}
	if b > 0 && a < minInt64+b {
		return 0, false
	}
	return a - b, true
}

func safeMulInt64(a, b int64) (int64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	if a == -1 && b == minInt64 {
		return 0, false
	}
	if b == -1 && a == minInt64 {
		return 0, false
	}
	p := a * b
	if p/b != a {
		return 0, false
	}
	return p, true
}

func absDiffInt64(a, b int64) int64 {
	if a == b {
		return 0
	}
	if a > b {
		d, ok := safeSubInt64(a, b)
		if !ok {
			return maxInt64
		}
		return d
	}
	d, ok := safeSubInt64(b, a)
	if !ok {
		return maxInt64
	}
	return d
}

// SafeBps computes floor(num * 10000 / den) using overflow-safe integer math,
// clamped to [0, 10000].
func SafeBps(num, den int64) int64 {
	if den <= 0 || num <= 0 {
		return 0
	}
	if num >= den {
		return 10000
	}
	if num <= maxInt64/10000 {
		return (num * 10000) / den
	}
	// Scale down both operands cleanly to avoid int64 multiplication overflow.
	scaledNum := num / 10000
	scaledDen := den / 10000
	if scaledDen <= 0 {
		return 10000
	}
	res := (scaledNum * 10000) / scaledDen
	if res > 10000 {
		return 10000
	}
	return res
}

// NetPositions computes deterministic per-participant net position
// (total active receivables minus total active payables) for every vertex
// appearing in edges. Panics on int64 overflow rather than silently wrapping.
func NetPositions(edges []Edge) map[string]int64 {
	net := make(map[string]int64)
	for _, e := range edges {
		if e.From != "" {
			if _, ok := net[e.From]; !ok {
				net[e.From] = 0
			}
		}
		if e.To != "" {
			if _, ok := net[e.To]; !ok {
				net[e.To] = 0
			}
		}
		if !isActiveEdge(e) {
			continue
		}
		if e.From == e.To {
			// Self-obligation contributes +Amount and -Amount = 0 net change.
			continue
		}
		nextFrom, ok := safeSubInt64(net[e.From], e.Amount)
		if !ok {
			panic("ringnet: int64 underflow computing debtor net position")
		}
		nextTo, ok := safeAddInt64(net[e.To], e.Amount)
		if !ok {
			panic("ringnet: int64 overflow computing creditor net position")
		}
		net[e.From] = nextFrom
		net[e.To] = nextTo
	}
	return net
}

// VerifyConservation returns true if and only if EVERY participant in the union
// of before and after has the exact same net position to the single ugnot.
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

// MaxNetDrift returns the maximum absolute net-position discrepancy across all
// participants between before and after. Zero if and only if VerifyConservation holds.
func MaxNetDrift(before, after map[string]int64) int64 {
	var maxDrift int64
	for k, v := range before {
		d := absDiffInt64(v, after[k])
		if d > maxDrift {
			maxDrift = d
		}
	}
	for k, v := range after {
		d := absDiffInt64(before[k], v)
		if d > maxDrift {
			maxDrift = d
		}
	}
	return maxDrift
}

// SortedNodes returns a sorted deduplicated slice of all vertex IDs referenced by edges.
func SortedNodes(edges []Edge) []string {
	seen := make(map[string]bool)
	for _, e := range edges {
		if e.From != "" {
			seen[e.From] = true
		}
		if e.To != "" {
			seen[e.To] = true
		}
	}
	nodes := make([]string, 0, len(seen))
	for k := range seen {
		nodes = append(nodes, k)
	}
	sort.Strings(nodes)
	return nodes
}

type adjEntry struct {
	to     string
	edgeID uint64
	amount int64
}

type adjEntrySlice []adjEntry

func (s adjEntrySlice) Len() int { return len(s) }
func (s adjEntrySlice) Less(i, j int) bool {
	if s[i].to != s[j].to {
		return s[i].to < s[j].to
	}
	return s[i].edgeID < s[j].edgeID
}
func (s adjEntrySlice) Swap(i, j int) { s[i], s[j] = s[j], s[i] }

// buildAdjacency constructs deterministic sorted adjacency lists from active edges.
// When parallel active edges exist between the same (u -> v) pair, the edge with
// the largest remaining amount (tie-break: lowest ID) is chosen as the primary
// representative for the current clearing round; remaining parallel edges naturally
// participate in subsequent rounds once the primary edge is reduced or cleared.
func buildAdjacency(edges []Edge) ([]string, map[string][]adjEntry) {
	nodeSet := make(map[string]bool)
	bestPair := make(map[string]Edge) // key = from + "\x00" + to

	for _, e := range edges {
		if !isActiveEdge(e) {
			continue
		}
		nodeSet[e.From] = true
		nodeSet[e.To] = true
		pk := e.From + "\x00" + e.To
		prev, exists := bestPair[pk]
		if !exists || e.Amount > prev.Amount || (e.Amount == prev.Amount && e.ID < prev.ID) {
			bestPair[pk] = e
		}
	}

	nodes := make([]string, 0, len(nodeSet))
	for n := range nodeSet {
		nodes = append(nodes, n)
	}
	sort.Strings(nodes)

	adj := make(map[string][]adjEntry, len(nodes))
	for _, e := range bestPair {
		adj[e.From] = append(adj[e.From], adjEntry{
			to:     e.To,
			edgeID: e.ID,
			amount: e.Amount,
		})
	}
	for u := range adj {
		list := adjEntrySlice(adj[u])
		sort.Sort(list)
		adj[u] = list
	}
	return nodes, adj
}

// FindNextCycle deterministically extracts an elementary directed cycle of length
// <= maxDepth from active edges.
//
// Algorithm: Canonical-minimum-vertex BFS (Johnson ordering + shortest-cycle theorem).
// Because every elementary cycle has a unique lexicographically smallest vertex s,
// a BFS starting at s restricted to vertices >= s finds a shortest closed walk
// through s in strictly O(V + E) time. By minimality, a shortest directed closed
// walk is guaranteed to be an elementary (simple) cycle with zero repeated internal
// vertices. Across all start vertices, the globally shortest elementary cycle is
// selected (tie-breaking by largest bottleneck volume, then lexicographically
// smallest start node & edge IDs).
//
// Returns (edgeIDs, closedNodePath, bottleneck), or (nil, nil, 0) if no cycle <= maxDepth exists.
func FindNextCycle(edges []Edge, maxDepth int) ([]uint64, []string, int64) {
	if maxDepth <= 0 {
		maxDepth = DefaultMaxDepth
	}
	nodes, adj := buildAdjacency(edges)
	if len(nodes) == 0 {
		return nil, nil, 0
	}

	var bestEdgeIDs []uint64
	var bestNodes []string
	var bestBottleneck int64

	for _, start := range nodes {
		// Fast check for length-1 self-loop.
		for _, ae := range adj[start] {
			if ae.to == start {
				eIDs := []uint64{ae.edgeID}
				nPath := []string{start, start}
				if isBetterCycle(eIDs, nPath, ae.amount, bestEdgeIDs, bestNodes, bestBottleneck) {
					bestEdgeIDs = eIDs
					bestNodes = nPath
					bestBottleneck = ae.amount
				}
			}
		}
		if len(bestEdgeIDs) == 1 {
			continue
		}

		// Standard BFS over subgraph {v | v >= start} up to maxDepth edges.
		depth := make(map[string]int)
		parentNode := make(map[string]string)
		parentEdge := make(map[string]adjEntry)
		queue := make([]string, 0, len(nodes))

		depth[start] = 0
		queue = append(queue, start)

		foundDepth := 0
		var localEdgeIDs []uint64
		var localNodes []string
		var localBottleneck int64

		for qHead := 0; qHead < len(queue); qHead++ {
			u := queue[qHead]
			du := depth[u]
			if du >= maxDepth {
				continue
			}
			// If we already found a shorter global cycle, stop early for this start node.
			if len(bestEdgeIDs) > 0 && du+1 > len(bestEdgeIDs) {
				break
			}
			if foundDepth > 0 && du+1 > foundDepth {
				break
			}

			for _, ae := range adj[u] {
				v := ae.to
				if v < start {
					continue
				}
				if v == start {
					// Reconstruct elementary cycle start -> ... -> u -> start.
					cycleLen := du + 1
					eIDs := make([]uint64, cycleLen)
					nPath := make([]string, cycleLen+1)
					nPath[0] = start
					nPath[cycleLen] = start
					eIDs[cycleLen-1] = ae.edgeID
					bn := ae.amount

					curr := u
					for step := cycleLen - 1; step >= 1; step-- {
						nPath[step] = curr
						pe := parentEdge[curr]
						eIDs[step-1] = pe.edgeID
						if pe.amount < bn {
							bn = pe.amount
						}
						curr = parentNode[curr]
					}

					if foundDepth == 0 {
						foundDepth = cycleLen
					}
					if isBetterCycle(eIDs, nPath, bn, localEdgeIDs, localNodes, localBottleneck) {
						localEdgeIDs = eIDs
						localNodes = nPath
						localBottleneck = bn
					}
					continue
				}

				if _, visited := depth[v]; !visited {
					// Only enqueue if there is still budget to close back to start.
					if du+1 < maxDepth {
						depth[v] = du + 1
						parentNode[v] = u
						parentEdge[v] = ae
						queue = append(queue, v)
					}
				}
			}
		}

		if len(localEdgeIDs) > 0 && isBetterCycle(localEdgeIDs, localNodes, localBottleneck, bestEdgeIDs, bestNodes, bestBottleneck) {
			bestEdgeIDs = localEdgeIDs
			bestNodes = localNodes
			bestBottleneck = localBottleneck
		}
	}

	return bestEdgeIDs, bestNodes, bestBottleneck
}

func isBetterCycle(candE []uint64, candN []string, candBN int64, bestE []uint64, bestN []string, bestBN int64) bool {
	if len(candE) == 0 || candBN <= 0 {
		return false
	}
	if len(bestE) == 0 {
		return true
	}
	// Prefer shorter cycles first (bilateral 2-cycles -> 3-cycles -> 4-cycles).
	if len(candE) != len(bestE) {
		return len(candE) < len(bestE)
	}
	// Among equal-length cycles, maximize cancelled bottleneck volume.
	if candBN != bestBN {
		return candBN > bestBN
	}
	// Deterministic lexicographical tie-breaker on node path, then edge IDs.
	for i := 0; i < len(candN) && i < len(bestN); i++ {
		if candN[i] != bestN[i] {
			return candN[i] < bestN[i]
		}
	}
	for i := 0; i < len(candE) && i < len(bestE); i++ {
		if candE[i] != bestE[i] {
			return candE[i] < bestE[i]
		}
	}
	return false
}

// ClearAllCycles iteratively extracts and cancels elementary directed cycles up
// to maxRounds rounds (each cycle bounded by maxDepth edges).
//
// Does NOT mutate the caller's input slice; returns a fresh updated slice and
// full round-by-round ClearingResult. Asserts exact net-position conservation
// after EVERY single round (panicking if any invariant were ever breached).
func ClearAllCycles(edges []Edge, maxRounds int, maxDepth int) ([]Edge, ClearingResult) {
	if maxRounds <= 0 {
		maxRounds = DefaultMaxRounds
	}
	if maxDepth <= 0 {
		maxDepth = DefaultMaxDepth
	}

	updated := make([]Edge, len(edges))
	copy(updated, edges)

	// Record initial active amounts & ID -> index map.
	idToIdx := make(map[uint64]int, len(updated))
	origActiveAmt := make([]int64, len(updated))
	for i, e := range updated {
		if _, dup := idToIdx[e.ID]; dup {
			panic("ringnet: duplicate edge ID")
		}
		idToIdx[e.ID] = i
		if isActiveEdge(e) {
			origActiveAmt[i] = e.Amount
			if updated[i].Status == "" {
				updated[i].Status = StatusActive
			}
		}
	}

	initialNet := NetPositions(updated)
	res := ClearingResult{
		Cycles:    make([]CycleMatch, 0),
		Conserved: true,
	}

	for round := 0; round < maxRounds; round++ {
		edgeIDs, nodePath, bottleneck := FindNextCycle(updated, maxDepth)
		if len(edgeIDs) == 0 || bottleneck <= 0 {
			break
		}

		grossCleared, ok := safeMulInt64(bottleneck, int64(len(edgeIDs)))
		if !ok {
			panic("ringnet: int64 overflow computing cycle gross cleared volume")
		}
		nextTotal, ok := safeAddInt64(res.TotalGrossCleared, grossCleared)
		if !ok {
			panic("ringnet: int64 overflow computing total gross cleared volume")
		}

		for _, eid := range edgeIDs {
			idx, exists := idToIdx[eid]
			if !exists {
				panic("ringnet: cycle references unknown edge ID")
			}
			if updated[idx].Amount < bottleneck {
				panic("ringnet: cycle bottleneck exceeds edge amount")
			}
			updated[idx].Amount -= bottleneck
			if updated[idx].Amount == 0 {
				updated[idx].Status = StatusCleared
			}
		}

		// Mathematical conservation check enforced on EVERY clearing round.
		afterRoundNet := NetPositions(updated)
		if !VerifyConservation(initialNet, afterRoundNet) {
			panic("ringnet: CRITICAL net-position conservation violated")
		}

		res.Cycles = append(res.Cycles, CycleMatch{
			EdgeIDs:      edgeIDs,
			Nodes:        nodePath,
			Bottleneck:   bottleneck,
			GrossCleared: grossCleared,
		})
		res.TotalGrossCleared = nextTotal
	}

	finalNet := NetPositions(updated)
	res.Conserved = VerifyConservation(initialNet, finalNet)
	res.MaxNetDrift = MaxNetDrift(initialNet, finalNet)
	if !res.Conserved || res.MaxNetDrift != 0 {
		panic("ringnet: CRITICAL final net-position conservation check failed")
	}

	for i, orig := range origActiveAmt {
		if orig <= 0 {
			continue
		}
		if updated[i].Amount == 0 {
			res.EdgesFullyCleared++
		} else if updated[i].Amount < orig {
			res.EdgesPartiallyReduced++
		}
	}

	return updated, res
}

// ComputeStats returns exact integer liquidity-efficiency metrics in basis points (10000 = 100.00%).
func ComputeStats(grossRegistered, grossCleared, cashSettled int64) ClearingStats {
	if grossRegistered < 0 {
		grossRegistered = 0
	}
	if grossCleared < 0 {
		grossCleared = 0
	}
	if cashSettled < 0 {
		cashSettled = 0
	}
	totalSettled, ok := safeAddInt64(grossCleared, cashSettled)
	if !ok {
		totalSettled = maxInt64
	}
	openResidual := grossRegistered - totalSettled
	if openResidual < 0 {
		openResidual = 0
	}
	return ClearingStats{
		GrossRegistered:      grossRegistered,
		GrossCleared:         grossCleared,
		CashSettled:          cashSettled,
		OpenResidual:         openResidual,
		LiquiditySavedBps:    SafeBps(grossCleared, totalSettled),
		ClearRatioOfGrossBps: SafeBps(grossCleared, grossRegistered),
	}
}
