package cleargraph

import "math"

// FindBestCycle deterministically searches for the highest-impact simple
// directed cycle of length 2..maxDepth within a strict DFS step budget.
//
// Each simple cycle is visited at most once from its lexicographically
// smallest node (Johnson canonical-start pruning). Cycles are ranked by:
//  1. Highest LiquiditySaved (len(Nodes) * Bottleneck)
//  2. Highest Bottleneck
//  3. Shortest cycle length (fewer obligations touched)
//  4. Lexicographically smallest canonical node path
func (g *Graph) FindBestCycle(maxDepth int) (*Cycle, bool) {
	if maxDepth <= 0 {
		maxDepth = DefaultMaxDepth
	}
	if maxDepth < 2 {
		maxDepth = 2
	}
	if maxDepth > HardMaxDepth {
		maxDepth = HardMaxDepth
	}

	nodes := g.Nodes()
	if len(nodes) < 2 {
		return nil, false
	}

	// Precompute sorted neighbor lists once so DFS stays deterministic and fast.
	adj := make(map[string][]string, len(nodes))
	for _, u := range nodes {
		nbrs := g.Neighbors(u)
		if len(nbrs) > 0 {
			adj[u] = nbrs
		}
	}

	var best *Cycle
	var bestKey string
	steps := 0

	path := make([]string, 0, maxDepth)
	inPath := make(map[string]bool, maxDepth)

	var dfs func(start, curr string, minEdge int64)
	dfs = func(start, curr string, minEdge int64) {
		if steps >= DefaultMaxSteps {
			return
		}
		steps++

		for _, nxt := range adj[curr] {
			if steps >= DefaultMaxSteps {
				return
			}
			w := g.edges[curr][nxt]
			if w <= 0 {
				continue
			}

			// Canonical pruning: only traverse nodes >= start so every cycle
			// is discovered solely from its lexicographically smallest node.
			if nxt < start {
				continue
			}

			nextMin := minEdge
			if w < nextMin {
				nextMin = w
			}

			if nxt == start {
				if len(path) >= 2 {
					saved, err := safeMulInt64(nextMin, int64(len(path)))
					if err != nil {
						// Saturate for comparison if theoretical overflow; ApplyCycle still checks.
						saved = math.MaxInt64
					}
					candNodes := make([]string, len(path))
					copy(candNodes, path)
					cand := &Cycle{
						Nodes:          candNodes,
						Bottleneck:     nextMin,
						LiquiditySaved: saved,
					}
					candKey := cycleKey(candNodes)
					if isBetterCycle(cand, candKey, best, bestKey) {
						best = cand
						bestKey = candKey
					}
				}
				continue
			}

			if len(path) >= maxDepth || inPath[nxt] {
				continue
			}

			inPath[nxt] = true
			path = append(path, nxt)
			dfs(start, nxt, nextMin)
			path = path[:len(path)-1]
			delete(inPath, nxt)
		}
	}

	for _, start := range nodes {
		if steps >= DefaultMaxSteps {
			break
		}
		if len(adj[start]) == 0 {
			continue
		}
		inPath[start] = true
		path = append(path, start)
		dfs(start, start, math.MaxInt64)
		path = path[:0]
		delete(inPath, start)
	}

	return best, best != nil
}

// FindCycle is an alias for FindBestCycle.
func (g *Graph) FindCycle(maxDepth int) (*Cycle, bool) {
	return g.FindBestCycle(maxDepth)
}

func isBetterCycle(cand *Cycle, candKey string, cur *Cycle, curKey string) bool {
	if cur == nil {
		return true
	}
	if cand.LiquiditySaved != cur.LiquiditySaved {
		return cand.LiquiditySaved > cur.LiquiditySaved
	}
	if cand.Bottleneck != cur.Bottleneck {
		return cand.Bottleneck > cur.Bottleneck
	}
	if len(cand.Nodes) != len(cur.Nodes) {
		return len(cand.Nodes) < len(cur.Nodes)
	}
	return candKey < curKey
}

// ApplyCycle atomically reduces every edge along `nodes[0]->nodes[1]->...->nodes[0]`
// by the cycle's minimum edge weight (bottleneck).
func (g *Graph) ApplyCycle(nodes []string) (*ClearingStep, error) {
	k := len(nodes)
	if k < 2 {
		return nil, ErrInvalidCycle
	}

	seen := make(map[string]bool, k)
	var bottleneck int64 = math.MaxInt64

	for i := 0; i < k; i++ {
		u := nodes[i]
		v := nodes[(i+1)%k]
		if u == "" || v == "" || u == v {
			return nil, ErrInvalidCycle
		}
		if seen[u] {
			return nil, ErrInvalidCycle
		}
		seen[u] = true

		w := g.Weight(u, v)
		if w <= 0 {
			return nil, ErrMissingEdge
		}
		if w < bottleneck {
			bottleneck = w
		}
	}

	saved, err := safeMulInt64(bottleneck, int64(k))
	if err != nil {
		return nil, err
	}

	for i := 0; i < k; i++ {
		u := nodes[i]
		v := nodes[(i+1)%k]
		rem := g.edges[u][v] - bottleneck
		if rem == 0 {
			delete(g.edges[u], v)
			if len(g.edges[u]) == 0 {
				delete(g.edges, u)
			}
		} else {
			g.edges[u][v] = rem
		}
	}

	outNodes := make([]string, k)
	copy(outNodes, nodes)
	return &ClearingStep{
		Nodes:          outNodes,
		Bottleneck:     bottleneck,
		LiquiditySaved: saved,
	}, nil
}

// ClearGreedy repeatedly discovers and clears the highest-impact directed cycle
// up to `maxCycles` iterations.
func (g *Graph) ClearGreedy(maxCycles int, maxDepth int) (*ClearingReport, error) {
	if maxCycles <= 0 {
		maxCycles = DefaultMaxCycles
	}
	if maxCycles > HardMaxCycles {
		maxCycles = HardMaxCycles
	}

	grossBefore, err := g.GrossDebt()
	if err != nil {
		return nil, err
	}

	report := &ClearingReport{
		GrossDebtBefore: grossBefore,
		GrossDebtAfter:  grossBefore,
	}

	for i := 0; i < maxCycles; i++ {
		cyc, ok := g.FindBestCycle(maxDepth)
		if !ok {
			break
		}
		step, err := g.ApplyCycle(cyc.Nodes)
		if err != nil {
			return nil, err
		}
		if math.MaxInt64-report.TotalBottleneck < step.Bottleneck {
			return nil, ErrOverflow
		}
		if math.MaxInt64-report.TotalLiquiditySaved < step.LiquiditySaved {
			return nil, ErrOverflow
		}
		report.Steps = append(report.Steps, *step)
		report.TotalBottleneck += step.Bottleneck
		report.TotalLiquiditySaved += step.LiquiditySaved
	}

	grossAfter, err := g.GrossDebt()
	if err != nil {
		return nil, err
	}
	report.GrossDebtAfter = grossAfter

	if grossBefore > 0 && report.TotalLiquiditySaved > 0 {
		if report.TotalLiquiditySaved <= math.MaxInt64/10000 {
			report.ReductionBps = (report.TotalLiquiditySaved * 10000) / grossBefore
		} else {
			// Fallback without overflow for huge numbers.
			report.ReductionBps = (report.TotalLiquiditySaved / (grossBefore / 10000))
		}
	}
	return report, nil
}
