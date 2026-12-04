// Package atlas_registry is the on-chain registry for Atlas, a realm
// dependency cartographer for Gno.land.
//
// Atlas runs off-chain: it crawls a realm's import graph from on-chain
// source (bounded breadth-first search over gno.land/r/... and
// gno.land/p/... imports), computes per-package metrics and transitive
// dependents ("blast radius"), and hashes a canonical, timestamp-free
// snapshot of the graph. This realm anchors that snapshot on-chain.
// Anyone may call RegisterSnapshot to record, for one seed package
// path, the SHA-256 hash of the snapshot (64 hex characters) plus the
// graph's node and edge counts. Only the latest snapshot per seed path
// is kept, together with how many snapshots that path has had, who
// recorded the latest one, and the chain height at which it was
// recorded.
//
// The registry is deliberately boring: it holds no coins and takes no
// payment (attached coins are rejected rather than stranded), it
// stores no banker or realm value, caller identity comes only from the
// crossing frame, every user-supplied string rendered by Render is
// markdown-sanitized, and Render iterates at most maxRenderEntries
// entries.
//
// The registry records snapshot hashes; it does not verify the crawl
// itself. Anyone can anchor any hash — the value is a public,
// timestamped history that later crawls can be checked against, not a
// trust oracle.
//
// Deploy note: this code does not reference its own package path. The
// module path in gnomod.toml is the deployer's address namespace,
// gno.land/r/<deployer-address>/atlas_registry.
package atlas_registry

import (
	"strconv"
	"strings"

	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	// maxPathLen bounds a seed package path. Package paths are at most
	// 256 characters, and the bound also caps storage and render size
	// per entry.
	maxPathLen = 256

	// maxRenderEntries bounds Render. The registry can grow without
	// limit, but one Render call never iterates more than this many
	// entries, so the page stays readable however large it gets.
	maxRenderEntries = 50

	// maxGraphCount bounds the node/edge counts a snapshot may claim.
	// Atlas crawls are capped far below this; the bound simply keeps
	// nonsense values out of the registry.
	maxGraphCount = 1000000
)

// snapshot is the latest Atlas snapshot recorded for one seed path. It
// is unexported and never returned by pointer: getters return copies of
// its fields, so no caller can mutate registry state through a
// returned value.
type snapshot struct {
	snapshotHash string  // lowercase hex, 64 characters
	nodeCount    int     // packages in the crawled graph
	edgeCount    int     // import edges in the crawled graph
	snapshots    int     // total snapshots recorded for this seed
	recorder     address // caller that recorded the latest snapshot
	height       int64   // chain height of the latest snapshot
}

// snapshots maps a seed package path to its latest *snapshot. The AVL
// tree persists each node separately, so reads and writes touch
// O(log n) nodes instead of loading the whole registry. The tree
// itself is never returned to callers.
var snapshots avl.Tree

// RegisterSnapshot records the latest Atlas dependency-graph snapshot
// for the seed package at seedPath: snapshotHash is the 64-character
// hex SHA-256 of the canonical snapshot, and nodeCount/edgeCount are
// the graph's package and import-edge counts. Registering a seed again
// replaces its latest snapshot and increments its snapshot count.
//
// The function is free: it takes no payment and rejects coins attached
// to a direct user call, which would otherwise be stranded in this
// realm. Invalid input panics, which rolls back the transaction and
// leaves the registry unchanged.
func RegisterSnapshot(cur realm, seedPath string, snapshotHash string, nodeCount int, edgeCount int) {
	assertNoSend(cur)
	validatePath(seedPath)
	validateSnapshotHash(snapshotHash)
	if nodeCount < 1 || nodeCount > maxGraphCount {
		panic("atlas_registry: nodeCount must be between 1 and 1000000")
	}
	if edgeCount < 0 || edgeCount > maxGraphCount {
		panic("atlas_registry: edgeCount must be between 0 and 1000000")
	}

	recorder := cur.Previous().Address()
	height := runtime.ChainHeight()
	hash := strings.ToLower(snapshotHash)

	if raw := snapshots.Get(seedPath); raw != nil {
		latest := raw.(*snapshot)
		latest.snapshotHash = hash
		latest.nodeCount = nodeCount
		latest.edgeCount = edgeCount
		latest.snapshots++
		latest.recorder = recorder
		latest.height = height
	} else {
		snapshots.Set(seedPath, &snapshot{
			snapshotHash: hash,
			nodeCount:    nodeCount,
			edgeCount:    edgeCount,
			snapshots:    1,
			recorder:     recorder,
			height:       height,
		})
	}

	chain.Emit(
		"SnapshotRegistered",
		"seedPath", seedPath,
		"snapshotHash", hash,
		"nodeCount", strconv.Itoa(nodeCount),
		"edgeCount", strconv.Itoa(edgeCount),
		"recorder", recorder.String(),
	)
}

// GetSnapshot returns the latest snapshot recorded for seedPath. found
// is false, and the other results are zero values, when no snapshot
// has been recorded for that path.
func GetSnapshot(seedPath string) (snapshotHash string, nodeCount int, edgeCount int, count int, recorder address, height int64, found bool) {
	raw := snapshots.Get(seedPath)
	if raw == nil {
		return "", 0, 0, 0, address(""), 0, false
	}
	latest := raw.(*snapshot)
	return latest.snapshotHash, latest.nodeCount, latest.edgeCount, latest.snapshots, latest.recorder, latest.height, true
}

// Count returns how many distinct seed paths have snapshots.
func Count() int {
	return snapshots.Size()
}

// Render returns the registry as Markdown for gnoweb: a table of seed
// packages with their latest snapshot hash and graph size, in stable
// path order. At most maxRenderEntries entries are shown, however
// large the registry grows, so iteration is always bounded. The
// sub-path is ignored; every sub-path shows the same table.
//
// Every user-supplied string in the table (the seed path, the snapshot
// hash, and the recorder address) is passed through
// sanitize.TableCell exactly once, so a registered path cannot inject
// markdown structure, links, or HTML into the page.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Atlas Registry\n\n")
	b.WriteString("Latest Atlas dependency-graph snapshot anchored on-chain per seed package. ")
	b.WriteString("Atlas maps who imports whom on Gno.land and how far a change would reach (blast radius).\n\n")
	b.WriteString("Mapped seeds: " + strconv.Itoa(Count()) + "\n\n")

	if Count() == 0 {
		b.WriteString("No snapshots anchored yet.\n")
		return b.String()
	}

	b.WriteString("| Seed package | Nodes | Edges | Snapshots | Snapshot hash | Recorder | Height |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")

	shown := 0
	snapshots.IterateByOffset(0, maxRenderEntries, func(key string, value any) bool {
		latest := value.(*snapshot)
		b.WriteString("| " + sanitize.TableCell(key))
		b.WriteString(" | " + strconv.Itoa(latest.nodeCount))
		b.WriteString(" | " + strconv.Itoa(latest.edgeCount))
		b.WriteString(" | " + strconv.Itoa(latest.snapshots))
		b.WriteString(" | " + sanitize.TableCell(latest.snapshotHash))
		b.WriteString(" | " + sanitize.TableCell(latest.recorder.String()))
		b.WriteString(" | " + strconv.FormatInt(latest.height, 10))
		b.WriteString(" |\n")
		shown++
		return false
	})

	if Count() > shown {
		b.WriteString("\nShowing the first " + strconv.Itoa(shown) +
			" of " + strconv.Itoa(Count()) + " mapped seeds, in path order.\n")
	}
	return b.String()
}

// assertNoSend rejects coins attached to a direct user call. This
// realm takes no payment and has no way to return coins, so accepting
// them would strand them. Only a direct user call (IsUserCall) can
// deliver coins to this realm; for a realm-to-realm call the
// transaction's coins went to the calling realm, not to this one, so
// OriginSend does not describe anything this realm received.
func assertNoSend(cur realm) {
	if !cur.Previous().IsUserCall() {
		return
	}
	if !unsafe.OriginSend().IsZero() {
		panic("atlas_registry: this function takes no payment; do not attach coins")
	}
}

func validatePath(path string) {
	if path == "" {
		panic("atlas_registry: seed path must not be empty")
	}
	if len(path) > maxPathLen {
		panic("atlas_registry: seed path must be at most 256 characters")
	}
	if !strings.HasPrefix(path, "gno.land/") {
		panic("atlas_registry: seed path must start with gno.land/")
	}
	if len(path) == len("gno.land/") {
		panic("atlas_registry: seed path must name a package below gno.land/")
	}
}

func validateSnapshotHash(snapshotHash string) {
	if len(snapshotHash) != 64 {
		panic("atlas_registry: snapshot hash must be 64 hex characters")
	}
	for i := 0; i < len(snapshotHash); i++ {
		c := snapshotHash[i]
		isDigit := c >= '0' && c <= '9'
		isLower := c >= 'a' && c <= 'f'
		isUpper := c >= 'A' && c <= 'F'
		if !isDigit && !isLower && !isUpper {
			panic("atlas_registry: snapshot hash must be 64 hex characters")
		}
	}
}
