// Package board is Assayer's on-chain report board, with commit-reveal
// attestations (assayer3).
//
// The assayer CLI audits a realm before deploy (logic bugs, state layout,
// gas and storage cost) and posts the result here. Every report is kept,
// versioned per package path.
//
// What an attestation proves here. On assayer2 the result was public as soon
// as it was submitted, so another wallet could "confirm" it by copying it.
// This board keeps the result sealed while other wallets attest:
//
//  1. Submit stores the report's metadata (package, source hash, tool and
//     engine, workload) and resultCommit = sha256(salt "\n" result), where
//     result = scores "\n" funcs "\n" findings. The result itself is not on
//     chain yet. An attestation window of Window blocks opens.
//  2. During the window any other wallet calls Attest(id, c) with
//     c = sha256(result "\n" its own address). Without the result it cannot
//     compute c, and it cannot reuse another wallet's c, which names that
//     wallet's address.
//  3. After the window, within RevealWindow blocks, the submitter calls
//     Reveal(id, salt, scores, funcs, findings), which must hash to
//     resultCommit. A report never revealed in time shows as "unrevealed".
//  4. After the reveal each attester calls Open(id). The realm recomputes c
//     for the caller and counts the attestation only if it matches.
//
// The salt keeps a guessable result (say, scores only) from being found by
// hashing guesses against resultCommit. This proves that each counted wallet
// knew the result before it was public. It does not prove independence
// against wallets that collude with the submitter or with each other.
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

// Windows, in blocks. Mainnet made a block every 3.5 s on 2026-12-12
// (2,256 blocks in 7,938 s), so DefaultWindow is about 23 hours.
const (
	DefaultWindow = 24000  // attestation window when Submit passes 0
	MinWindow     = 300    // about 18 minutes
	MaxWindow     = 200000 // about 8 days
	RevealWindow  = 24000  // after the attestation window, for Reveal
	MinSaltLen    = 32     // hex characters
	MaxSaltLen    = 128
)

// Report states.
const (
	StateOpen      = "open"      // attestations accepted, result sealed
	StateReveal    = "reveal"    // window closed, waiting for the submitter to reveal
	StateRevealed  = "revealed"  // result public; attesters can Open
	StateUnrevealed = "unrevealed" // the submitter did not reveal in time
)

// Report is one benchmark submission.
type Report struct {
	ID         int
	PkgPath    string
	Version    int // 1-based, per PkgPath
	SourceHash string
	Tool       string // e.g. "assayer/0.5.0 engine:6eba2e0d9474 gno:1.8.0"
	Submitter  address
	Height     int64
	// Workload is the gas benchmark config (JSON) the costs were measured
	// with; empty when no gas was measured.
	Workload string
	// ResultCommit is sha256(salt "\n" scores "\n" funcs "\n" findings).
	ResultCommit string
	OpenUntil    int64 // last block that accepts Attest
	RevealBy     int64 // last block that accepts Reveal
	Revealed     bool
	Salt         string // set by Reveal

	// Sealed maps each attester's address to its commitment, until Open.
	Sealed *avl.Tree
	// Confirmations maps each opened, matching attestation's address to the
	// block it was opened at. It is the attestation count.
	Confirmations *avl.Tree

	// Set by Reveal.
	Overall  int
	Security int
	State    int
	Cost     int
	Quality  int
	Funcs    []FuncBench
	Findings []Finding
}

var (
	reports = avl.NewTree() // padded id -> *Report
	byPkg   = avl.NewTree() // pkgPath -> *avl.Tree (padded version -> *Report)
	seen    = avl.NewTree() // pkgPath|hash|submitter -> id
	bySub   = avl.NewTree() // pkgPath|submitter -> newest revealed *Report from that submitter
	nextID  = 1
)

// Submit stores a report's metadata and the commitment to its result, and
// opens the attestation window. It returns the report id.
//
//	resultCommit: sha256 hex of salt "\n" scores "\n" funcs "\n" findings
//	window:       attestation window in blocks; 0 means DefaultWindow
//
// The assayer CLI builds these for you (assayer submit -commit) and keeps
// the salt until you reveal (assayer reveal).
func Submit(cur realm, pkgPath, sourceHash, tool, workload, resultCommit string, window int) int {
	caller := cur.Previous().Address()

	if pkgPath == "" || len(pkgPath) > MaxPkgPathLen || !strings.HasPrefix(pkgPath, "gno.land/") || !only(pkgPath, lower+digits+"_./-") {
		panic("invalid pkgPath")
	}
	if !isHex(sourceHash) || len(sourceHash) != SourceHashLen {
		panic("sourceHash must be 64 hex chars")
	}
	if !isHex(resultCommit) || len(resultCommit) != SourceHashLen {
		panic("resultCommit must be 64 hex chars")
	}
	if len(tool) > MaxToolLen || !only(tool, lower+digits+"_./-: ") {
		panic("invalid tool")
	}
	if len(workload) > MaxWorkloadLen || !printable(workload) {
		panic("invalid workload: printable ASCII, no backticks, at most 4096 bytes")
	}
	if window == 0 {
		window = DefaultWindow
	}
	if window < MinWindow || window > MaxWindow {
		panic("window must be between " + strconv.Itoa(MinWindow) + " and " + strconv.Itoa(MaxWindow) + " blocks")
	}
	key := pkgPath + "|" + sourceHash + "|" + caller.String()
	if seen.Has(key) {
		panic("report already submitted for this source")
	}

	h := runtime.ChainHeight()
	r := &Report{
		ID:            nextID,
		PkgPath:       pkgPath,
		SourceHash:    sourceHash,
		Tool:          tool,
		Submitter:     caller,
		Height:        h,
		Workload:      workload,
		ResultCommit:  resultCommit,
		OpenUntil:     h + int64(window),
		RevealBy:      h + int64(window) + RevealWindow,
		Sealed:        avl.NewTree(),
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
	nextID++

	chain.Emit("ReportSubmitted",
		"id", strconv.Itoa(r.ID),
		"pkgpath", pkgPath,
		"version", strconv.Itoa(r.Version),
		"openUntil", strconv.FormatInt(r.OpenUntil, 10),
	)
	return r.ID
}

// Attest records a sealed attestation of report id during its window:
// commitment = sha256 hex of scores "\n" funcs "\n" findings "\n" <caller
// address>. The submitter cannot attest, and each address attests once.
// It returns how many sealed attestations the report holds.
func Attest(cur realm, id int, commitment string) int {
	caller := cur.Previous().Address()
	r := mustReport(id)
	if caller == r.Submitter {
		panic("the submitter cannot attest their own report")
	}
	if runtime.ChainHeight() > r.OpenUntil {
		panic("the attestation window of report " + strconv.Itoa(id) + " is closed")
	}
	if !isHex(commitment) || len(commitment) != SourceHashLen {
		panic("commitment must be 64 hex chars")
	}
	if r.Sealed.Has(caller.String()) || r.Confirmations.Has(caller.String()) {
		panic("already attested by this address")
	}
	r.Sealed.Set(caller.String(), commitment)
	chain.Emit("ReportAttested", "id", strconv.Itoa(id), "by", caller.String())
	return r.Sealed.Size()
}

// Reveal publishes the result of report id. Only the submitter can reveal,
// only after the attestation window and before RevealBy, and only a result
// that hashes to the report's resultCommit with salt.
func Reveal(cur realm, id int, salt, scores, funcs, findings string) {
	caller := cur.Previous().Address()
	r := mustReport(id)
	if caller != r.Submitter {
		panic("only the submitter can reveal")
	}
	if r.Revealed {
		panic("report " + strconv.Itoa(id) + " is already revealed")
	}
	h := runtime.ChainHeight()
	if h <= r.OpenUntil {
		panic("too early: the attestation window is open until block " + strconv.FormatInt(r.OpenUntil, 10))
	}
	if h > r.RevealBy {
		panic("too late: report " + strconv.Itoa(id) + " had to be revealed by block " + strconv.FormatInt(r.RevealBy, 10))
	}
	if len(salt) < MinSaltLen || len(salt) > MaxSaltLen || !isHex(salt) {
		panic("salt must be 32 to 128 hex chars")
	}
	if len(scores) > maxScoresInput || len(funcs) > maxFieldsInput || len(findings) > maxFieldsInput {
		panic("input too large")
	}
	if commitOf(salt, resultOf(scores, funcs, findings)) != r.ResultCommit {
		panic("the result does not match the commitment of report " + strconv.Itoa(id))
	}
	sc := parseScores(scores)
	r.Overall, r.Security, r.State, r.Cost, r.Quality = sc[0], sc[1], sc[2], sc[3], sc[4]
	r.Funcs = parseFuncs(funcs)
	r.Findings = parseFindings(findings)
	// Open recomputes the result from the parsed fields, so it must be the
	// exact bytes that were committed (no "+5", "05" or spaces).
	if r.result() != resultOf(scores, funcs, findings) {
		panic("the result is not in canonical form (as assayer writes it)")
	}
	r.Salt = salt
	r.Revealed = true
	bySub.Set(r.PkgPath+"|"+r.Submitter.String(), r)
	chain.Emit("ReportRevealed", "id", strconv.Itoa(id), "overall", strconv.Itoa(r.Overall))
}

// Open counts the caller's sealed attestation of a revealed report if it
// matches the result. It returns the report's attestation count.
func Open(cur realm, id int) int {
	caller := cur.Previous().Address()
	r := mustReport(id)
	if !r.Revealed {
		panic("report " + strconv.Itoa(id) + " is not revealed yet")
	}
	c, ok := r.Sealed.Get(caller.String()).(string)
	if !ok {
		if r.Confirmations.Has(caller.String()) {
			panic("already opened by this address")
		}
		panic("no sealed attestation from this address")
	}
	if c != attestationOf(r.result(), caller.String()) {
		panic("this attestation does not match the revealed result of report " + strconv.Itoa(id))
	}
	r.Sealed.Remove(caller.String())
	r.Confirmations.Set(caller.String(), runtime.ChainHeight())
	chain.Emit("ReportAttestationOpened",
		"id", strconv.Itoa(id),
		"by", caller.String(),
		"attestations", strconv.Itoa(r.Confirmations.Size()),
	)
	return r.Confirmations.Size()
}

// StateOf is a report's state at the current block.
func StateOf(r *Report) string {
	h := runtime.ChainHeight()
	switch {
	case r.Revealed:
		return StateRevealed
	case h <= r.OpenUntil:
		return StateOpen
	case h <= r.RevealBy:
		return StateReveal
	}
	return StateUnrevealed
}

// GetReport returns a report by id, or nil.
func GetReport(id int) *Report {
	r, _ := reports.Get(pad(id)).(*Report)
	return r
}

func mustReport(id int) *Report {
	r := GetReport(id)
	if r == nil {
		panic("no such report")
	}
	return r
}

// result is the canonical result string of a revealed report.
func (r *Report) result() string {
	var f, n []string
	for _, x := range r.Funcs {
		f = append(f, x.Name+"|"+x.Class+"|"+strconv.Itoa(x.MaxN)+"|"+strconv.FormatInt(x.GasAtMaxN, 10)+"|"+
			strconv.FormatInt(x.GasPerItem, 10)+"|"+strconv.FormatInt(x.StorageBytes, 10))
	}
	for _, x := range r.Findings {
		n = append(n, x.Rule+"|"+x.Severity+"|"+x.File+"|"+strconv.Itoa(x.Line))
	}
	return resultOf(strconv.Itoa(r.Overall)+","+strconv.Itoa(r.Security)+","+strconv.Itoa(r.State)+","+
		strconv.Itoa(r.Cost)+","+strconv.Itoa(r.Quality), strings.Join(f, ";"), strings.Join(n, ";"))
}

// AttestationCount returns how many opened attestations report id has.
func AttestationCount(id int) int {
	r := GetReport(id)
	if r == nil {
		return 0
	}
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

// LatestRevealed returns the newest revealed report for pkgPath, or nil. It
// looks at the newest 50 versions only, so it stays cheap.
func LatestRevealed(pkgPath string) *Report {
	versions := versionsOf(pkgPath)
	if versions == nil {
		return nil
	}
	var found *Report
	versions.ReverseIterateByOffset(0, 50, func(_ string, v any) bool {
		if r := v.(*Report); r.Revealed {
			found = r
			return true
		}
		return false
	})
	return found
}

// ScoreBy returns the newest revealed overall score that submitter published
// for pkgPath, and how many other wallets attested that report.
//
// Scores are claims by their submitter: the board does not re-run audits.
// A realm that gates on a score must choose whose reports it trusts and how
// many attestations it requires; never gate on Latest, which anyone can write.
func ScoreBy(pkgPath string, submitter address) (score, attestations int, ok bool) {
	r, found := bySub.Get(pkgPath + "|" + submitter.String()).(*Report)
	if !found || r == nil {
		return 0, 0, false
	}
	return r.Overall, r.Confirmations.Size(), true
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

// resultOf is the canonical result string the hashes cover.
func resultOf(scores, funcs, findings string) string {
	return scores + "\n" + funcs + "\n" + findings
}

// sha is the sha256 hex of s.
func sha(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// commitOf is the submitter's commitment: sha256(salt "\n" result).
func commitOf(salt, result string) string { return sha(salt + "\n" + result) }

// attestationOf is an attester's commitment: sha256(result "\n" address).
func attestationOf(result, addr string) string { return sha(result + "\n" + addr) }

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
