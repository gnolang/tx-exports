// Package lantern_registry is the on-chain registry for Lantern, a
// security scanner for Gno realms.
//
// The Lantern scanner runs off-chain: it fetches a realm's source,
// checks it against known interrealm pitfalls, and produces a report
// with a score from 0 to 100. This realm anchors the result on-chain.
// Anyone may call RegisterReport to record, for one inspected realm
// path, the SHA-256 hash of the report (64 hex characters) and its
// score. Only the latest report per path is kept, together with how
// many times that path has been inspected, who recorded the latest
// report, and the chain height at which it was recorded.
//
// The registry is deliberately boring, so that it passes Lantern's own
// scanner: it holds no coins and takes no payment (attached coins are
// rejected rather than stranded), it stores no banker or realm value,
// caller identity comes only from the crossing frame, every
// user-supplied string rendered by Render is markdown-sanitized, and
// Render iterates at most maxRenderEntries entries.
//
// Deploy note: this code does not reference its own package path. The
// placeholder module path in gnomod.toml (gno.land/r/lantern_registry)
// must be replaced with the deployer's address namespace,
// gno.land/r/<deployer-address>/lantern_registry, before deploying.
package lantern_registry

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
	// maxPathLen bounds an inspected realm path. Package paths are at
	// most 256 characters, and the bound also caps storage and render
	// size per entry.
	maxPathLen = 256

	// maxRenderEntries bounds Render. The registry can grow without
	// limit, but one Render call never iterates more than this many
	// entries, so the page stays readable however large it gets.
	maxRenderEntries = 50
)

// report is the latest inspection recorded for one realm path. It is
// unexported and never returned by pointer: getters return copies of
// its fields, so no caller can mutate registry state through a
// returned value.
type report struct {
	reportHash  string  // lowercase hex, 64 characters
	score       int     // 0..100
	inspections int     // total reports recorded for this path
	recorder    address // caller that recorded the latest report
	height      int64   // chain height of the latest report
}

// reports maps an inspected realm path to its latest *report. The AVL
// tree persists each node separately, so reads and writes touch
// O(log n) nodes instead of loading the whole registry. The tree
// itself is never returned to callers.
var reports avl.Tree

// RegisterReport records the latest Lantern inspection of the realm at
// path: reportHash is the 64-character hex hash of the off-chain
// report and score is its 0..100 score. Registering a path again
// replaces its latest report and increments its inspection count.
//
// The function is free: it takes no payment and rejects coins attached
// to a direct user call, which would otherwise be stranded in this
// realm. Invalid input panics, which rolls back the transaction and
// leaves the registry unchanged.
func RegisterReport(cur realm, path string, reportHash string, score int) {
	if !cur.IsCurrent() {
		panic("lantern_registry: spoofed realm handle")
	}
	assertNoSend(cur)
	validatePath(path)
	validateReportHash(reportHash)
	if score < 0 || score > 100 {
		panic("lantern_registry: score must be between 0 and 100")
	}

	recorder := cur.Previous().Address()
	height := runtime.ChainHeight()
	hash := strings.ToLower(reportHash)

	if raw := reports.Get(path); raw != nil {
		latest := raw.(*report)
		latest.reportHash = hash
		latest.score = score
		latest.inspections++
		latest.recorder = recorder
		latest.height = height
	} else {
		reports.Set(path, &report{
			reportHash:  hash,
			score:       score,
			inspections: 1,
			recorder:    recorder,
			height:      height,
		})
	}

	chain.Emit(
		"ReportRegistered",
		"path", path,
		"reportHash", hash,
		"score", strconv.Itoa(score),
		"recorder", recorder.String(),
	)
}

// GetReport returns the latest report recorded for path. found is
// false, and the other results are zero values, when no report has
// been recorded for that path.
func GetReport(path string) (reportHash string, score int, inspections int, recorder address, height int64, found bool) {
	raw := reports.Get(path)
	if raw == nil {
		return "", 0, 0, address(""), 0, false
	}
	latest := raw.(*report)
	return latest.reportHash, latest.score, latest.inspections, latest.recorder, latest.height, true
}

// Count returns how many distinct realm paths have been inspected.
func Count() int {
	return reports.Size()
}

// Grade maps a 0..100 score to a letter grade: A from 90, B from 75,
// C from 60, D from 40, and F below 40.
func Grade(score int) string {
	switch {
	case score >= 90:
		return "A"
	case score >= 75:
		return "B"
	case score >= 60:
		return "C"
	case score >= 40:
		return "D"
	default:
		return "F"
	}
}

// Render returns the registry as Markdown for gnoweb: a table of
// inspected realms with their latest score and grade, in stable path
// order. At most maxRenderEntries entries are shown, however large the
// registry grows, so iteration is always bounded. The sub-path is
// ignored; every sub-path shows the same table.
//
// Every user-supplied string in the table (the realm path, the report
// hash, and the recorder address) is passed through
// sanitize.TableCell exactly once, so a registered path cannot inject
// markdown structure, links, or HTML into the page.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Lantern Registry\n\n")
	b.WriteString("Latest Lantern security-inspection score anchored on-chain per realm. ")
	b.WriteString("Scores run from 0 (worst) to 100 (best).\n\n")
	b.WriteString("Inspected realms: " + strconv.Itoa(Count()) + "\n\n")

	if Count() == 0 {
		b.WriteString("No realms inspected yet.\n")
		return b.String()
	}

	b.WriteString("| Realm | Score | Grade | Inspections | Report hash | Recorder | Height |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")

	shown := 0
	reports.IterateByOffset(0, maxRenderEntries, func(key string, value any) bool {
		latest := value.(*report)
		b.WriteString("| " + sanitize.TableCell(key))
		b.WriteString(" | " + strconv.Itoa(latest.score))
		b.WriteString(" | " + Grade(latest.score))
		b.WriteString(" | " + strconv.Itoa(latest.inspections))
		b.WriteString(" | " + sanitize.TableCell(latest.reportHash))
		b.WriteString(" | " + sanitize.TableCell(latest.recorder.String()))
		b.WriteString(" | " + strconv.FormatInt(latest.height, 10))
		b.WriteString(" |\n")
		shown++
		return false
	})

	if Count() > shown {
		b.WriteString("\nShowing the first " + strconv.Itoa(shown) +
			" of " + strconv.Itoa(Count()) + " inspected realms, in path order.\n")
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
		panic("lantern_registry: this function takes no payment; do not attach coins")
	}
}

func validatePath(path string) {
	if path == "" {
		panic("lantern_registry: path must not be empty")
	}
	if len(path) > maxPathLen {
		panic("lantern_registry: path must be at most 256 characters")
	}
	if !strings.HasPrefix(path, "gno.land/") {
		panic("lantern_registry: path must start with gno.land/")
	}
	if len(path) == len("gno.land/") {
		panic("lantern_registry: path must name a package below gno.land/")
	}
}

func validateReportHash(reportHash string) {
	if len(reportHash) != 64 {
		panic("lantern_registry: report hash must be 64 hex characters")
	}
	for i := 0; i < len(reportHash); i++ {
		c := reportHash[i]
		isDigit := c >= '0' && c <= '9'
		isLower := c >= 'a' && c <= 'f'
		isUpper := c >= 'A' && c <= 'F'
		if !isDigit && !isLower && !isUpper {
			panic("lantern_registry: report hash must be 64 hex characters")
		}
	}
}
