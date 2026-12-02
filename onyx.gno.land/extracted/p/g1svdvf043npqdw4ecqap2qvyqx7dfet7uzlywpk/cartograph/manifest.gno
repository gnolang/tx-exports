package cartograph

import (
	"errors"
	"sort"
	"strings"
)

const (
	KindRealm   = "realm"
	KindPackage = "package"

	BadgePure             = "PURE"
	BadgeReadOnly         = "READ_ONLY"
	BadgeStateful         = "STATEFUL"
	BadgeTreasuryCritical = "TREASURY_CRITICAL"
)

var (
	ErrEmptyPath   = errors.New("cartograph: package path cannot be empty")
	ErrInvalidPath = errors.New("cartograph: path must start with gno.land/p/ or gno.land/r/ and contain valid segments")
	ErrInvalidKind = errors.New("cartograph: kind must be 'realm' or 'package'")
)

// Node represents an indexed Gno package or realm in the ecosystem dependency graph.
type Node struct {
	Path          string
	Kind          string // "realm" | "package"
	ExportsCount  int
	CrossingCount int
	UsesBanker    bool
	HasRender     bool
	Category      string
	Summary       string
	Imports       []string
	UpdatedHeight int64
}

// ParseCSVList normalizes a comma-separated list of package paths by trimming
// whitespace, dropping empty entries, deduplicating, and sorting canonically.
func ParseCSVList(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}

	parts := strings.Split(raw, ",")
	seen := make(map[string]struct{}, len(parts))
	out := make([]string, 0, len(parts))

	for _, p := range parts {
		clean := strings.TrimSpace(p)
		if clean == "" {
			continue
		}
		if _, exists := seen[clean]; exists {
			continue
		}
		seen[clean] = struct{}{}
		out = append(out, clean)
	}

	if len(out) == 0 {
		return nil
	}
	sort.Strings(out)
	return out
}

// ValidatePath verifies that path is a canonical gno.land package or realm path.
func ValidatePath(path string) error {
	if path == "" {
		return ErrEmptyPath
	}

	var rest string
	switch {
	case strings.HasPrefix(path, "gno.land/r/"):
		rest = strings.TrimPrefix(path, "gno.land/r/")
	case strings.HasPrefix(path, "gno.land/p/"):
		rest = strings.TrimPrefix(path, "gno.land/p/")
	default:
		return ErrInvalidPath
	}

	if rest == "" || strings.HasSuffix(rest, "/") {
		return ErrInvalidPath
	}

	segments := strings.Split(rest, "/")
	for _, seg := range segments {
		if seg == "" || seg == "." || seg == ".." {
			return ErrInvalidPath
		}
		for i := 0; i < len(seg); i++ {
			c := seg[i]
			isLower := c >= 'a' && c <= 'z'
			isUpper := c >= 'A' && c <= 'Z'
			isDigit := c >= '0' && c <= '9'
			isPunct := c == '_' || c == '-'
			if !isLower && !isUpper && !isDigit && !isPunct {
				return ErrInvalidPath
			}
		}
	}

	return nil
}

// ValidateKind checks whether kind is one of the supported node kinds.
func ValidateKind(kind string) error {
	if kind != KindRealm && kind != KindPackage {
		return ErrInvalidKind
	}
	return nil
}

// InferKind returns KindRealm for gno.land/r/... paths and KindPackage otherwise.
func InferKind(path string) string {
	if strings.HasPrefix(path, "gno.land/r/") {
		return KindRealm
	}
	return KindPackage
}

// HasCycle performs deterministic 3-color DFS from start to detect any cycle
// reachable from start in the directed adjacency list adj.
func HasCycle(adj map[string][]string, start string) bool {
	if start == "" || len(adj) == 0 {
		return false
	}

	// color: 0 = unvisited, 1 = visiting (on stack), 2 = visited
	color := make(map[string]int)

	var dfs func(u string) bool
	dfs = func(u string) bool {
		color[u] = 1
		neighbors := sortedCopy(adj[u])
		for _, v := range neighbors {
			switch color[v] {
			case 1:
				return true
			case 0:
				if dfs(v) {
					return true
				}
			}
		}
		color[u] = 2
		return false
	}

	return dfs(start)
}

// ComputeBlastRadius performs a deterministic breadth-first traversal on
// reverseAdj starting from target and returns all transitive dependent paths
// in sorted order (excluding target itself).
func ComputeBlastRadius(reverseAdj map[string][]string, target string) []string {
	if target == "" || len(reverseAdj) == 0 {
		return nil
	}

	visited := make(map[string]struct{})
	visited[target] = struct{}{}

	queue := []string{target}
	dependents := make([]string, 0)

	for len(queue) > 0 {
		curr := queue[0]
		queue = queue[1:]

		nexts := sortedCopy(reverseAdj[curr])
		for _, dep := range nexts {
			if dep == "" {
				continue
			}
			if _, seen := visited[dep]; seen {
				continue
			}
			visited[dep] = struct{}{}
			dependents = append(dependents, dep)
			queue = append(queue, dep)
		}
	}

	if len(dependents) == 0 {
		return nil
	}
	sort.Strings(dependents)
	return dependents
}

// RiskScore computes a deterministic surface complexity score and risk badge
// for a package or realm node.
func RiskScore(node Node) (int, string) {
	exports := node.ExportsCount
	if exports < 0 {
		exports = 0
	}
	crossing := node.CrossingCount
	if crossing < 0 {
		crossing = 0
	}

	score := exports*2 + crossing*10 + len(node.Imports)*3
	if node.Kind == KindRealm {
		score += 10
	}
	if node.HasRender {
		score += 5
	}
	if node.UsesBanker {
		score += 40
	}

	switch {
	case node.UsesBanker:
		return score, BadgeTreasuryCritical
	case node.Kind == KindRealm && crossing > 0:
		return score, BadgeStateful
	case node.Kind == KindRealm || node.HasRender:
		return score, BadgeReadOnly
	default:
		return score, BadgePure
	}
}

func sortedCopy(in []string) []string {
	if len(in) == 0 {
		return nil
	}
	cp := make([]string, len(in))
	copy(cp, in)
	sort.Strings(cp)
	return cp
}
