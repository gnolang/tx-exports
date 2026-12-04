// Package realmscope is the RealmScope registry realm: an on-chain
// registry of Gno.land realms and the pattern-based findings recorded
// against them, plus a score per realm.
//
// What it is: anyone can register a realm (path, owner, description).
// The curator (claimed once after deploy) records findings against a
// registered realm. Each finding has a severity; the realm's score
// starts at 100 and drops by the severity weight of every finding:
//
//	Critical -50, High -25, Medium -10, Low -3, Info -0 (floor 0).
//
// Honest design note — read this first:
//
// A Gno realm CANNOT introspect another realm's source code at runtime.
// There is no on-chain API to read a realm's .gno files, list its
// functions, or run a scanner inside the chain. Any design claiming
// RealmScope "scans realms on-chain" would be false.
//
// So RealmScope is two honest halves:
//  1. This realm: a registry + findings ledger. It stores what a human
//     or an off-chain tool reported, and it computes the score. It does
//     NOT discover findings by itself.
//  2. scripts/scan.py: an OFF-CHAIN scanner that fetches a realm's
//     source from gnoweb ($download) and pattern-checks it for common
//     issues (public fund-moving functions without an owner check,
//     unlimited mint, missing pause/kill-switch, hardcoded addresses,
//     unchecked arithmetic). Its output is a list of findings the
//     curator can record here with AddFinding.
//
// Every finding is labelled as a PATTERN-BASED HYPOTHESIS, not a
// confirmed bug. A pattern match means "a human should look here", not
// "this realm is exploitable". The Render page and the README say this
// plainly; do not claim otherwise.
//
// The registry is also not an authority: anyone can register any path,
// and the recorded owner is whatever the registrant claimed. The
// curator can remove realms and findings (moderation), and the score
// is only as good as the findings recorded.
//
// Money: this realm holds no funds and moves no coins. It is a
// read-mostly registry. No banker, no payments, no -send accepted.
//
// All time is in blocks, from runtime.ChainHeight().
package realmscope

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// MaxScore is the score of a realm with no findings.
const MaxScore int64 = 100

// Severity weights (points deducted per finding).
const (
	WeightCritical int64 = 50
	WeightHigh     int64 = 25
	WeightMedium   int64 = 10
	WeightLow      int64 = 3
	WeightInfo     int64 = 0
)

// MaxTitleLen / MaxDetailLen cap on-chain storage per finding.
const (
	MaxTitleLen  = 200
	MaxDetailLen = 1000
	MaxDescLen   = 500
)

// MaxRealms / MaxFindings cap the registry so one spam run cannot grow
// state without bound. The curator can remove entries to make room.
const (
	MaxRealms   = 200
	MaxFindings = 1000
)

// RealmEntry is one registered realm.
type RealmEntry struct {
	Path         string
	Owner        address
	Description  string
	RegisteredAt int64
	Score        int64
	FindingCount int64
}

// Finding is one pattern-based finding recorded against a realm.
// It is a hypothesis, not a confirmed bug — see the package comment.
type Finding struct {
	Realm    string
	Severity string
	Title    string
	Detail   string
	Height   int64
	Reporter address
}

var (
	// pkgPath is this realm's on-chain path, captured at deploy time.
	pkgPath string

	// curator moderates the registry: records/removes findings and
	// removes realms. Claimed once via ClaimCurator right after deploy.
	curator    address
	curatorSet bool

	// realms is the registry, in registration order.
	realms []RealmEntry

	// findings is every finding, in recording order.
	findings []Finding
)

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
}

// ---------------------------------------------------------------------------
// Internal registry logic.
//
// These functions take explicit caller addresses and heights and return
// "" on success or a human-readable reason on failure. They never panic
// and never move coins, so the unit tests can drive every rule without
// a chain or a wallet. The thin crossing wrappers below add the caller
// authentication (cur.Previous().IsUserCall()).
// ---------------------------------------------------------------------------

func isCurator(caller address) bool {
	return curatorSet && caller == curator
}

// resetForTest restores fresh-registry state. Test-only setup helper:
// unexported, so no transaction can ever call it on-chain.
func resetForTest() {
	curator = address("")
	curatorSet = false
	realms = []RealmEntry{}
	findings = []Finding{}
}

// claimCurator makes caller the curator. Only the first claim succeeds.
func claimCurator(caller address) string {
	if curatorSet {
		return "curator already set"
	}
	curator = caller
	curatorSet = true
	return ""
}

// findRealm returns the index of path in realms, or -1.
func findRealm(path string) int {
	for i, r := range realms {
		if r.Path == path {
			return i
		}
	}
	return -1
}

// severityWeight returns the score deduction for a severity, and
// whether the severity is valid.
func severityWeight(sev string) (int64, bool) {
	switch sev {
	case "Critical":
		return WeightCritical, true
	case "High":
		return WeightHigh, true
	case "Medium":
		return WeightMedium, true
	case "Low":
		return WeightLow, true
	case "Info":
		return WeightInfo, true
	default:
		return 0, false
	}
}

// scoreFor computes a realm's score from the findings recorded against
// it: 100 minus the severity weights, floored at 0.
func scoreFor(path string) int64 {
	score := MaxScore
	for _, f := range findings {
		if f.Realm != path {
			continue
		}
		w, _ := severityWeight(f.Severity)
		score -= w
	}
	if score < 0 {
		score = 0
	}
	return score
}

// recountRealm refreshes a realm entry's Score and FindingCount from
// the findings ledger. Call after any add/remove of findings.
func recountRealm(path string) {
	i := findRealm(path)
	if i < 0 {
		return
	}
	count := int64(0)
	for _, f := range findings {
		if f.Realm == path {
			count++
		}
	}
	realms[i].Score = scoreFor(path)
	realms[i].FindingCount = count
}

// registerRealm adds a realm to the registry. Anyone may register;
// the recorded owner is whatever the registrant claimed (the registry
// is not an authority — see the package comment).
func registerRealm(caller address, path string, owner address, desc string, height int64) string {
	if !strings.HasPrefix(path, "gno.land/r/") {
		return "path must start with gno.land/r/"
	}
	if len(path) > 200 {
		return "path too long"
	}
	if owner == address("") {
		return "owner must not be empty"
	}
	if len(desc) > MaxDescLen {
		return "description too long"
	}
	if findRealm(path) >= 0 {
		return "realm already registered"
	}
	if len(realms) >= MaxRealms {
		return "registry is full"
	}
	_ = caller // registration is open; the caller is not recorded
	realms = append(realms, RealmEntry{
		Path:         path,
		Owner:        owner,
		Description:  desc,
		RegisteredAt: height,
		Score:        MaxScore,
		FindingCount: 0,
	})
	return ""
}

// addFinding records a pattern-based finding against a registered
// realm. Curator only. The finding is a hypothesis, not a confirmed
// bug — the title/detail should say what pattern matched.
func addFinding(caller address, path, sev, title, detail string, height int64, reporter address) string {
	if !isCurator(caller) {
		return "only the curator can add findings"
	}
	if findRealm(path) < 0 {
		return "realm is not registered"
	}
	if _, ok := severityWeight(sev); !ok {
		return "invalid severity (use Critical, High, Medium, Low or Info)"
	}
	if title == "" {
		return "title must not be empty"
	}
	if len(title) > MaxTitleLen {
		return "title too long"
	}
	if len(detail) > MaxDetailLen {
		return "detail too long"
	}
	if len(findings) >= MaxFindings {
		return "findings ledger is full"
	}
	findings = append(findings, Finding{
		Realm:    path,
		Severity: sev,
		Title:    title,
		Detail:   detail,
		Height:   height,
		Reporter: reporter,
	})
	recountRealm(path)
	return ""
}

// removeFinding removes the nth finding recorded against a realm
// (0-based, in recording order). Curator only. The score is recomputed.
func removeFinding(caller address, path string, n int64) string {
	if !isCurator(caller) {
		return "only the curator can remove findings"
	}
	if findRealm(path) < 0 {
		return "realm is not registered"
	}
	if n < 0 {
		return "finding index must be >= 0"
	}
	// Locate the nth finding for this realm in the global ledger.
	seen := int64(-1)
	for i, f := range findings {
		if f.Realm != path {
			continue
		}
		seen++
		if seen == n {
			findings = append(findings[:i], findings[i+1:]...)
			recountRealm(path)
			return ""
		}
	}
	return "no such finding for this realm"
}

// removeRealm unregisters a realm and drops all its findings.
// Curator only (moderation).
func removeRealm(caller address, path string) string {
	if !isCurator(caller) {
		return "only the curator can remove realms"
	}
	i := findRealm(path)
	if i < 0 {
		return "realm is not registered"
	}
	realms = append(realms[:i], realms[i+1:]...)
	kept := []Finding{}
	for _, f := range findings {
		if f.Realm != path {
			kept = append(kept, f)
		}
	}
	findings = kept
	return ""
}

// itoa64 formats an int64 without importing anything beyond strconv.
func itoa64(v int64) string {
	return strconv.Itoa(int(v))
}

// sanitize strips characters that would let stored free text (realm
// descriptions, finding titles/details) break out of the Render
// markdown: backticks, brackets, and newlines. Render-only; the
// stored values are unchanged.
func sanitize(s string) string {
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// ---------------------------------------------------------------------------
// Crossing wrappers (the on-chain entry points).
//
// Guard order on every mutator: cur.Previous().IsUserCall() — direct
// wallet calls only. Caller identity is ALWAYS cur.Previous().Address(),
// never a transaction parameter.
// ---------------------------------------------------------------------------

// ClaimCurator makes the caller the registry curator. Only the first
// claim succeeds — call it immediately after deploy, from the deployer
// key.
func ClaimCurator(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("realmscope: only direct wallet calls may claim curatorship")
	}
	if reason := claimCurator(cur.Previous().Address()); reason != "" {
		panic("realmscope: claim curator rejected: " + reason)
	}
}

// RegisterRealm adds a realm to the registry. Anyone may call it; the
// recorded owner is the address given (the registry is not an
// authority). Attach no coins.
func RegisterRealm(cur realm, path string, owner address, desc string) {
	if !cur.Previous().IsUserCall() {
		panic("realmscope: only direct wallet calls may register realms")
	}
	if reason := registerRealm(cur.Previous().Address(), path, owner, desc, runtime.ChainHeight()); reason != "" {
		panic("realmscope: register realm rejected: " + reason)
	}
}

// AddFinding records a pattern-based finding against a registered
// realm. Curator only. The finding is a hypothesis, not a confirmed
// bug.
func AddFinding(cur realm, path, sev, title, detail string) {
	if !cur.Previous().IsUserCall() {
		panic("realmscope: only direct wallet calls may add findings")
	}
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	if reason := addFinding(caller, path, sev, title, detail, height, caller); reason != "" {
		panic("realmscope: add finding rejected: " + reason)
	}
}

// RemoveFinding removes the nth finding for a realm (0-based, in
// recording order). Curator only.
func RemoveFinding(cur realm, path string, n int64) {
	if !cur.Previous().IsUserCall() {
		panic("realmscope: only direct wallet calls may remove findings")
	}
	if reason := removeFinding(cur.Previous().Address(), path, n); reason != "" {
		panic("realmscope: remove finding rejected: " + reason)
	}
}

// RemoveRealm unregisters a realm and drops all its findings. Curator
// only.
func RemoveRealm(cur realm, path string) {
	if !cur.Previous().IsUserCall() {
		panic("realmscope: only direct wallet calls may remove realms")
	}
	if reason := removeRealm(cur.Previous().Address(), path); reason != "" {
		panic("realmscope: remove realm rejected: " + reason)
	}
}

// ---------------------------------------------------------------------------
// Read-only views (callable via gnokey query vm/qeval, no transaction).
// ---------------------------------------------------------------------------

// Curator returns the registry curator (empty address before
// ClaimCurator).
func Curator() address { return curator }

// RealmCount returns the number of registered realms.
func RealmCount() int64 { return int64(len(realms)) }

// FindingCount returns the total number of recorded findings.
func FindingCount() int64 { return int64(len(findings)) }

// RealmPaths returns all registered realm paths, in registration order.
func RealmPaths() []string {
	out := []string{}
	for _, r := range realms {
		out = append(out, r.Path)
	}
	return out
}

// RealmScore returns a realm's score (100 with no findings), or -1 if
// the realm is not registered.
func RealmScore(path string) int64 {
	i := findRealm(path)
	if i < 0 {
		return -1
	}
	return realms[i].Score
}

// RealmFindingCount returns how many findings a realm has, or -1 if
// the realm is not registered.
func RealmFindingCount(path string) int64 {
	i := findRealm(path)
	if i < 0 {
		return -1
	}
	return realms[i].FindingCount
}

// RealmOwner returns the recorded owner of a realm, or the empty
// address if it is not registered.
func RealmOwner(path string) address {
	i := findRealm(path)
	if i < 0 {
		return address("")
	}
	return realms[i].Owner
}

// RealmDescription returns a realm's recorded description, or "" if it
// is not registered.
func RealmDescription(path string) string {
	i := findRealm(path)
	if i < 0 {
		return ""
	}
	return realms[i].Description
}

// RealmRegisteredAt returns the block height a realm was registered at,
// or -1 if it is not registered.
func RealmRegisteredAt(path string) int64 {
	i := findRealm(path)
	if i < 0 {
		return -1
	}
	return realms[i].RegisteredAt
}

// Findings returns all findings recorded against a realm, in recording
// order.
func Findings(path string) []Finding {
	out := []Finding{}
	for _, f := range findings {
		if f.Realm == path {
			out = append(out, f)
		}
	}
	return out
}

// AllFindings returns every recorded finding, in recording order.
func AllFindings() []Finding { return findings }
