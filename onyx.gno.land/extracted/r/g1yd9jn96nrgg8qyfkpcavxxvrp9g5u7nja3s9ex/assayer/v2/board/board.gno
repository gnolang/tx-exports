// Package board is Assayer's on-chain report board.
//
// The assayer CLI audits a realm before deploy (logic bugs, state layout,
// gas and storage cost) and posts the result here with Submit. Every report
// is kept, versioned per package path, so anyone can see on gnoweb whether a
// realm got safer, cheaper or more expensive between deploys.
//
// What the board does and does not prove: a report is published by the
// wallet that ran the audit. The board checks its format and size, records
// who sent it and fingerprints the result, but it does not re-run the audit.
// Each report carries what is needed to re-run it (source hash, tool and
// engine version, gno version, the gas workload); anyone who re-runs it and
// gets the identical result can Confirm it, and the board counts those
// independent re-runs. A score is a claim by its submitter until then.
//
// The board follows its own advice: all state lives in avl trees, inputs are
// size-capped and Render is paginated.
package board

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Input limits. They keep one submission from bloating the realm's storage.
const (
	MaxPkgPathLen  = 256
	MaxToolLen     = 64
	MaxWorkloadLen = 4096
	MaxFuncs       = 32
	MaxFindings    = 64
	MaxNameLen     = 64
	MaxFileLen     = 64
	SourceHashLen  = 64 // hex sha256
	maxFieldsInput = 8192
	maxScoresInput = 32
)

var validClasses = map[string]bool{
	"O(1)": true, "O(log n)": true, "O(n)": true,
	"O(n log n)": true, "O(n^2)": true, "?": true,
}

var validSeverities = map[string]bool{
	"critical": true, "high": true, "medium": true, "low": true, "info": true,
}

// FuncBench is the measured cost of one function or Render path.
type FuncBench struct {
	Name         string // "Post", "Render:" (Render with its path)
	Class        string // fitted complexity, e.g. "O(n)"
	MaxN         int    // largest state size measured
	GasAtMaxN    int64  // gas used at MaxN
	GasPerItem   int64  // marginal gas per extra entry at MaxN
	StorageBytes int64  // storage delta of one call at MaxN
}

// Finding is one static-analysis result with its source location.
type Finding struct {
	Rule     string
	Severity string
	File     string
	Line     int
}

// Report is one benchmark submission.
type Report struct {
	ID         int
	PkgPath    string
	Version    int // 1-based, per PkgPath
	SourceHash string
	Tool       string // e.g. "assayer/0.2.0 engine:1a2b3c4d5e6f gno:1.8.0"
	Submitter  address
	Height     int64
	// Workload is the gas benchmark config (JSON) the costs were measured
	// with; empty when no gas was measured.
	Workload string
	// ResultHash is sha256(scores "\n" funcs "\n" findings) of the submitted
	// strings: a re-run that produces the same bytes can Confirm the report.
	ResultHash string
	// Confirmations maps the address of each independent re-run (never the
	// submitter) to the block height it was confirmed at.
	Confirmations *avl.Tree

	Overall  int
	Security int // logic bugs and access control
	State    int // state layout and storage growth
	Cost     int // measured gas
	Quality  int // tests, docs

	Funcs    []FuncBench
	Findings []Finding
}

var (
	reports = avl.NewTree() // padded id -> *Report
	byPkg   = avl.NewTree() // pkgPath -> *avl.Tree (padded version -> *Report)
	seen    = avl.NewTree() // pkgPath|hash|submitter -> id
	bySub   = avl.NewTree() // pkgPath|submitter -> newest *Report from that submitter
	nextID  = 1
)

// Submit stores a benchmark report and returns its id.
//
//	scores:   "overall,security,state,cost,quality" (each 0-100)
//	funcs:    "name|class|maxN|gasAtMaxN|gasPerItem|storageBytes;..."
//	findings: "rule|severity|file|line;..."
//	workload: the bench config JSON the gas was measured with, or ""
//
// The assayer CLI builds these strings for you (assayer submit).
// A submitter can post a given source hash of a package only once.
// The board stores what the submitter sent; it does not re-run the audit.
func Submit(cur realm, pkgPath, sourceHash, tool, scores, funcs, findings, workload string) int {
	caller := cur.Previous().Address()

	if pkgPath == "" || len(pkgPath) > MaxPkgPathLen || !strings.HasPrefix(pkgPath, "gno.land/") || !only(pkgPath, lower+digits+"_./-") {
		panic("invalid pkgPath")
	}
	if !isHex(sourceHash) || len(sourceHash) != SourceHashLen {
		panic("sourceHash must be 64 hex chars")
	}
	if len(tool) > MaxToolLen || !only(tool, lower+digits+"_./-: ") {
		panic("invalid tool")
	}
	if len(workload) > MaxWorkloadLen || !printable(workload) {
		panic("invalid workload: printable ASCII, no backticks, at most 4096 bytes")
	}
	if len(scores) > maxScoresInput || len(funcs) > maxFieldsInput || len(findings) > maxFieldsInput {
		panic("input too large")
	}

	// Validate every field before touching state, so a bad submission always
	// gets the error that describes it.
	s := parseScores(scores)
	fb := parseFuncs(funcs)
	fs := parseFindings(findings)

	key := pkgPath + "|" + sourceHash + "|" + caller.String()
	if seen.Has(key) {
		panic("report already submitted for this source")
	}

	r := &Report{
		ID:         nextID,
		PkgPath:    pkgPath,
		SourceHash: sourceHash,
		Tool:       tool,
		Submitter:  caller,
		Height:     runtime.ChainHeight(),
		Overall:    s[0],
		Security:   s[1],
		State:      s[2],
		Cost:       s[3],
		Quality:    s[4],
		Funcs:      fb,
		Findings:   fs,
		Workload:   workload,
		ResultHash: resultHash(scores, funcs, findings),
		Confirmations: avl.NewTree(),
	}

	var versions *avl.Tree
	if v, ok := byPkg.Get(pkgPath).(*avl.Tree); ok {
		versions = v
	} else {
		versions = avl.NewTree()
		byPkg.Set(pkgPath, versions)
	}
	r.Version = versions.Size() + 1
	versions.Set(pad(r.Version), r)

	reports.Set(pad(r.ID), r)
	seen.Set(key, r.ID)
	bySub.Set(pkgPath+"|"+caller.String(), r)
	nextID++

	chain.Emit("ReportSubmitted",
		"id", strconv.Itoa(r.ID),
		"pkgpath", pkgPath,
		"version", strconv.Itoa(r.Version),
		"overall", strconv.Itoa(r.Overall),
	)
	return r.ID
}

// GetReport returns a report by id, or nil.
func GetReport(id int) *Report {
	r, _ := reports.Get(pad(id)).(*Report)
	return r
}

// Confirm records that the caller re-ran report id and got exactly the
// same result: scores, funcs and findings must hash to the report's
// ResultHash (run `assayer verify <id>`, which prints them). The submitter
// cannot confirm their own report, and each address confirms once.
// It returns how many independent re-runs the report now has.
func Confirm(cur realm, id int, scores, funcs, findings string) int {
	caller := cur.Previous().Address()
	r := GetReport(id)
	if r == nil {
		panic("no such report")
	}
	if caller == r.Submitter {
		panic("the submitter cannot confirm their own report")
	}
	if len(scores) > maxScoresInput || len(funcs) > maxFieldsInput || len(findings) > maxFieldsInput {
		panic("input too large")
	}
	if resultHash(scores, funcs, findings) != r.ResultHash {
		panic("result differs from report " + strconv.Itoa(id) + ": not confirmed")
	}
	if r.Confirmations.Has(caller.String()) {
		panic("already confirmed by this address")
	}
	r.Confirmations.Set(caller.String(), runtime.ChainHeight())
	chain.Emit("ReportConfirmed",
		"id", strconv.Itoa(id),
		"by", caller.String(),
		"confirmations", strconv.Itoa(r.Confirmations.Size()),
	)
	return r.Confirmations.Size()
}

// Latest returns the newest report for pkgPath, from any submitter, or nil.
// Anyone can submit, so do not act on it without checking who sent it.
func Latest(pkgPath string) *Report {
	versions := versionsOf(pkgPath)
	if versions == nil || versions.Size() == 0 {
		return nil
	}
	_, v := versions.GetByIndex(versions.Size() - 1)
	return v.(*Report)
}

// ScoreBy returns the newest overall score that submitter published for
// pkgPath, and how many other addresses re-ran that report and confirmed it.
//
// Scores are claims by their submitter: the board does not re-run audits.
// A realm that gates on a score must choose whose reports it trusts and how
// many independent confirmations it requires; never gate on Latest, which
// anyone can write.
func ScoreBy(pkgPath string, submitter address) (score, confirmations int, ok bool) {
	r, found := bySub.Get(pkgPath + "|" + submitter.String()).(*Report)
	if !found || r == nil {
		return 0, 0, false
	}
	return r.Overall, r.Confirmations.Size(), true
}

// ConfirmationCount returns how many independent re-runs confirmed report id.
func ConfirmationCount(id int) int {
	r := GetReport(id)
	if r == nil {
		return 0
	}
	return r.Confirmations.Size()
}

// Count returns the number of stored reports.
func Count() int { return reports.Size() }

// PackageCount returns the number of distinct package paths benchmarked.
func PackageCount() int { return byPkg.Size() }

func versionsOf(pkgPath string) *avl.Tree {
	v := byPkg.Get(pkgPath)
	if v == nil {
		return nil
	}
	return v.(*avl.Tree)
}

// ---- parsing ----

func parseScores(s string) [5]int {
	var out [5]int
	parts := strings.Split(s, ",")
	if len(parts) != 5 {
		panic("scores must have 5 values")
	}
	for i, p := range parts {
		out[i] = mustInt(p, 0, 100, "score")
	}
	return out
}

func parseFuncs(s string) []FuncBench {
	if s == "" {
		return nil
	}
	entries := strings.Split(s, ";")
	if len(entries) > MaxFuncs {
		panic("too many funcs")
	}
	out := make([]FuncBench, 0, len(entries))
	for _, e := range entries {
		f := strings.Split(e, "|")
		if len(f) != 6 {
			panic("func entry needs 6 fields: " + e)
		}
		if f[0] == "" || len(f[0]) > MaxNameLen || !only(f[0], lower+upper+digits+"_:/.?=&-") {
			panic("bad func name")
		}
		if !validClasses[f[1]] {
			panic("bad complexity class: " + f[1])
		}
		out = append(out, FuncBench{
			Name:         f[0],
			Class:        f[1],
			MaxN:         mustInt(f[2], 0, 1000000000, "maxN"),
			GasAtMaxN:    mustInt64(f[3], "gasAtMaxN"),
			GasPerItem:   mustInt64(f[4], "gasPerItem"),
			StorageBytes: mustInt64(f[5], "storageBytes"),
		})
	}
	return out
}

func parseFindings(s string) []Finding {
	if s == "" {
		return nil
	}
	entries := strings.Split(s, ";")
	if len(entries) > MaxFindings {
		panic("too many findings")
	}
	out := make([]Finding, 0, len(entries))
	for _, e := range entries {
		f := strings.Split(e, "|")
		if len(f) != 4 {
			panic("finding entry needs 4 fields: " + e)
		}
		if f[0] == "" || len(f[0]) > 16 || !only(f[0], upper+digits+"-") {
			panic("bad rule id")
		}
		if !validSeverities[f[1]] {
			panic("bad severity: " + f[1])
		}
		if len(f[2]) > MaxFileLen || !only(f[2], lower+upper+digits+"_./-") {
			panic("bad file name")
		}
		out = append(out, Finding{
			Rule:     f[0],
			Severity: f[1],
			File:     f[2],
			Line:     mustInt(f[3], 0, 1000000, "line"),
		})
	}
	return out
}

func mustInt(s string, lo, hi int, what string) int {
	n, err := strconv.Atoi(strings.TrimSpace(s))
	if err != nil || n < lo || n > hi {
		panic("bad " + what + ": " + s)
	}
	return n
}

func mustInt64(s string, what string) int64 {
	n, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil {
		panic("bad " + what + ": " + s)
	}
	return n
}

// Character sets for submitted text. Everything a report stores is later
// written into markdown and links, so only plain identifier characters pass.
const (
	lower  = "abcdefghijklmnopqrstuvwxyz"
	upper  = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
	digits = "0123456789"
)

func only(s, allowed string) bool {
	for i := 0; i < len(s); i++ {
		if strings.IndexByte(allowed, s[i]) < 0 {
			return false
		}
	}
	return true
}

func isHex(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// resultHash fingerprints a submitted result exactly as sent.
func resultHash(scores, funcs, findings string) string {
	sum := sha256.Sum256([]byte(scores + "\n" + funcs + "\n" + findings))
	return hex.EncodeToString(sum[:])
}

// printable allows JSON text but nothing that can break out of a markdown
// code block or a JSON string as the board renders it.
func printable(s string) bool {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c > 0x7e || c == '`' {
			return false
		}
	}
	return true
}

// pad gives fixed-width keys so avl order matches numeric order.
func pad(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
