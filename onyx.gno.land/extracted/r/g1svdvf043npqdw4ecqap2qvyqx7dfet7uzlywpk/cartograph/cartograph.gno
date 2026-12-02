package cartograph

import (
	"chain"
	"chain/runtime"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk/cartograph"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
)

const realmPath = "/r/g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk/cartograph"

var (
	// Ownable tracks the realm deployer/maintainer for optional admin extensions.
	Ownable = ownable.NewWithAddress("g1svdvf043npqdw4ecqap2qvyqx7dfet7uzlywpk")

	// nodes maps canonical pkgPath -> *cartograph.Node.
	nodes = avl.NewTree()

	// reverseDeps maps importedPkgPath -> *avl.Tree of dependentPkgPath -> struct{}{}.
	// Gives O(log n) lookup for "Who imports this package?".
	reverseDeps = avl.NewTree()

	// endorsements maps canonical pkgPath -> int count of unique user endorsements.
	endorsements = avl.NewTree()

	// endorsementVoters maps canonical pkgPath -> *avl.Tree of voterAddrStr -> struct{}{}.
	endorsementVoters = avl.NewTree()

	totalIndexed   int
	totalEdges     int
	lastSyncHeight int64
)

// RegisterNode indexes or updates a Gno package or realm node and maintains
// the forward and reverse dependency indexes cleanly.
func RegisterNode(
	cur realm,
	pkgPath, kind, category, summary, importsCSV string,
	exportsCount, crossingCount int,
	usesBanker, hasRender bool,
) {
	node := registerNodeInternal(
		pkgPath, kind, category, summary, importsCSV,
		exportsCount, crossingCount, usesBanker, hasRender,
	)

	chain.Emit(
		"RegisterNode",
		"path", node.Path,
		"kind", node.Kind,
		"edges", strconv.Itoa(len(node.Imports)),
	)
}

// BatchRegister indexes multiple nodes in a single transaction.
// Each non-empty line uses pipe-delimited fields:
// pkgPath|kind|category|summary|importsCSV|exportsCount|crossingCount|usesBanker|hasRender
func BatchRegister(cur realm, rowsRaw string) {
	lines := strings.Split(rowsRaw, "\n")
	count := 0

	for i, rawLine := range lines {
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}

		fields := strings.Split(line, "|")
		if len(fields) != 9 {
			panic("cartograph: BatchRegister line " + strconv.Itoa(i+1) + " must have 9 pipe-delimited fields")
		}

		pkgPath := strings.TrimSpace(fields[0])
		kind := strings.TrimSpace(fields[1])
		category := strings.TrimSpace(fields[2])
		summary := strings.TrimSpace(fields[3])
		importsCSV := strings.TrimSpace(fields[4])

		exportsCount, err := strconv.Atoi(strings.TrimSpace(fields[5]))
		if err != nil {
			panic("cartograph: invalid exportsCount on line " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		crossingCount, err := strconv.Atoi(strings.TrimSpace(fields[6]))
		if err != nil {
			panic("cartograph: invalid crossingCount on line " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		usesBanker, err := strconv.ParseBool(strings.TrimSpace(fields[7]))
		if err != nil {
			panic("cartograph: invalid usesBanker on line " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		hasRender, err := strconv.ParseBool(strings.TrimSpace(fields[8]))
		if err != nil {
			panic("cartograph: invalid hasRender on line " + strconv.Itoa(i+1) + ": " + err.Error())
		}

		registerNodeInternal(
			pkgPath, kind, category, summary, importsCSV,
			exportsCount, crossingCount, usesBanker, hasRender,
		)
		count++
	}

	chain.Emit(
		"BatchRegister",
		"count", strconv.Itoa(count),
	)
}

// Endorse records a single user endorsement for an indexed node.
// Requires a direct user call (EOA) and prevents double-voting per address.
func Endorse(cur realm, pkgPath string) {
	if !cur.Previous().IsUserCall() {
		panic("cartograph: Endorse requires a direct user call")
	}

	pkgPath = strings.TrimSpace(pkgPath)
	if !nodes.Has(pkgPath) {
		panic("cartograph: cannot endorse unknown node " + pkgPath)
	}

	caller := cur.Previous().Address().String()

	var voters *avl.Tree
	if raw := endorsementVoters.Get(pkgPath); raw != nil {
		voters = raw.(*avl.Tree)
	} else {
		voters = avl.NewTree()
		endorsementVoters.Set(pkgPath, voters)
	}

	if voters.Has(caller) {
		panic("cartograph: caller already endorsed " + pkgPath)
	}

	voters.Set(caller, struct{}{})

	current := 0
	if rawCount := endorsements.Get(pkgPath); rawCount != nil {
		current = rawCount.(int)
	}
	endorsements.Set(pkgPath, current+1)

	chain.Emit(
		"Endorse",
		"path", pkgPath,
		"voter", caller,
		"total", strconv.Itoa(current+1),
	)
}

// GetNode returns a copy of the indexed node if present.
func GetNode(pkgPath string) (cartograph.Node, bool) {
	raw := nodes.Get(pkgPath)
	if raw == nil {
		return cartograph.Node{}, false
	}
	n := raw.(*cartograph.Node)
	cp := *n
	if len(n.Imports) > 0 {
		cp.Imports = make([]string, len(n.Imports))
		copy(cp.Imports, n.Imports)
	}
	return cp, true
}

// GetEndorsements returns the number of unique user endorsements for pkgPath.
func GetEndorsements(pkgPath string) int {
	raw := endorsements.Get(pkgPath)
	if raw == nil {
		return 0
	}
	return raw.(int)
}

// GetDirectDependents returns the sorted direct dependents of pkgPath in O(log n + k).
func GetDirectDependents(pkgPath string) []string {
	raw := reverseDeps.Get(pkgPath)
	if raw == nil {
		return nil
	}
	depTree := raw.(*avl.Tree)
	out := make([]string, 0, depTree.Size())
	depTree.Iterate("", "", func(k string, _ any) bool {
		out = append(out, k)
		return false
	})
	return out
}

// GetBlastRadius computes all transitive dependents of pkgPath using p/cartograph.
func GetBlastRadius(pkgPath string) []string {
	revAdj := buildReverseAdjMap()
	return cartograph.ComputeBlastRadius(revAdj, pkgPath)
}

// GetStats returns total indexed nodes, total dependency edges, and last sync block height.
func GetStats() (int, int, int64) {
	return totalIndexed, totalEdges, lastSyncHeight
}

func registerNodeInternal(
	pkgPath, kind, category, summary, importsCSV string,
	exportsCount, crossingCount int,
	usesBanker, hasRender bool,
) *cartograph.Node {
	pkgPath = strings.TrimSpace(pkgPath)
	if err := cartograph.ValidatePath(pkgPath); err != nil {
		panic(err.Error())
	}

	kind = strings.TrimSpace(kind)
	if kind == "" {
		kind = cartograph.InferKind(pkgPath)
	}
	if err := cartograph.ValidateKind(kind); err != nil {
		panic(err.Error())
	}

	imports := cartograph.ParseCSVList(importsCSV)
	filteredImports := make([]string, 0, len(imports))
	for _, imp := range imports {
		if err := cartograph.ValidatePath(imp); err != nil {
			panic("cartograph: invalid import path " + imp + ": " + err.Error())
		}
		if imp == pkgPath {
			continue
		}
		filteredImports = append(filteredImports, imp)
	}

	// Remove stale reverse edges if updating an existing node.
	if existingRaw := nodes.Get(pkgPath); existingRaw != nil {
		oldNode := existingRaw.(*cartograph.Node)
		for _, oldImp := range oldNode.Imports {
			removeReverseEdge(oldImp, pkgPath)
			totalEdges--
		}
	}

	// Add new reverse edges.
	for _, imp := range filteredImports {
		addReverseEdge(imp, pkgPath)
		totalEdges++
	}

	height := runtime.ChainHeight()
	node := &cartograph.Node{
		Path:          pkgPath,
		Kind:          kind,
		ExportsCount:  exportsCount,
		CrossingCount: crossingCount,
		UsesBanker:    usesBanker,
		HasRender:     hasRender,
		Category:      strings.TrimSpace(category),
		Summary:       strings.TrimSpace(summary),
		Imports:       filteredImports,
		UpdatedHeight: height,
	}

	nodes.Set(pkgPath, node)
	totalIndexed = nodes.Size()
	lastSyncHeight = height

	return node
}

func addReverseEdge(importedPath, dependentPath string) {
	var depTree *avl.Tree
	if raw := reverseDeps.Get(importedPath); raw != nil {
		depTree = raw.(*avl.Tree)
	} else {
		depTree = avl.NewTree()
		reverseDeps.Set(importedPath, depTree)
	}
	depTree.Set(dependentPath, struct{}{})
}

func removeReverseEdge(importedPath, dependentPath string) {
	raw := reverseDeps.Get(importedPath)
	if raw == nil {
		return
	}
	depTree := raw.(*avl.Tree)
	depTree.Remove(dependentPath)
	if depTree.Size() == 0 {
		reverseDeps.Remove(importedPath)
	}
}

func buildForwardAdjMap() map[string][]string {
	adj := make(map[string][]string, nodes.Size())
	nodes.Iterate("", "", func(k string, v any) bool {
		n := v.(*cartograph.Node)
		if len(n.Imports) > 0 {
			cp := make([]string, len(n.Imports))
			copy(cp, n.Imports)
			adj[k] = cp
		}
		return false
	})
	return adj
}

func buildReverseAdjMap() map[string][]string {
	revAdj := make(map[string][]string, reverseDeps.Size())
	reverseDeps.Iterate("", "", func(imported string, v any) bool {
		depTree := v.(*avl.Tree)
		deps := make([]string, 0, depTree.Size())
		depTree.Iterate("", "", func(dep string, _ any) bool {
			deps = append(deps, dep)
			return false
		})
		sort.Strings(deps)
		revAdj[imported] = deps
		return false
	})
	return revAdj
}
