// Package registry stores Tapster scan attestations and exposes
// IsVerified / Score for any realm to import (A6).
//
// Trust model (spec 24.9.4, [ĐỀ XUẤT]):
//   - the score is computed by the deterministic rules in
//     gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/score/v0 (ruleVersion recorded);
//   - only the scanner address may write; it is set at deployment to the
//     deployer and can be handed over (event emitted), never to move funds —
//     this realm holds no funds at all;
//   - each attestation pins the code hash of the scanned package; if the
//     code changes the scanner revokes it, and IsVerifiedHash lets a caller
//     check a hash it computed itself;
//   - HONEYPOT ⇒ score 0 ⇒ IsVerified == false, enforced here regardless of
//     what the scanner submits.
//
// A score is not investment advice.
package registry

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj/tapster/score/v0"
)

// Attestation is one scan result.
type Attestation struct {
	PkgPath     string
	CodeHash    string
	Score       int
	Label       string
	RuleVersion string
	Findings    string // comma-separated finding codes
	Height      int64
	Revoked     bool
	Submissions int // how many times this path was submitted for scanning
}

var (
	scanner      address
	attestations *avl.Tree // pkgPath -> *Attestation
	queue        *avl.Tree // pkgPath -> submitter address string
	realmPath    string
)

// deployerScanner is the fallback scanner when init has no origin caller
// (e.g. in tests). scripts/deploy.sh replaces it with the deployer address.
const deployerScanner = address("g1dcvhx38d80v5zjhhtlx55exnevm4x7ltycgwzj")

func init(cur realm) {
	scanner = unsafe.OriginCaller()
	if scanner == "" {
		scanner = deployerScanner
	}
	attestations = avl.NewTree()
	queue = avl.NewTree()
	realmPath = cur.PkgPath()
}

func assert(cond bool, msg string) {
	if !cond {
		panic("registry: " + msg)
	}
}

func onlyScanner(cur realm) {
	assert(cur.Previous().Address() == scanner, "only the scanner can do this")
}

// Scanner returns the address allowed to write attestations.
func Scanner() address { return scanner }

// SetScanner hands the scanner role over (current scanner only).
func SetScanner(cur realm, next address) {
	onlyScanner(cur)
	assert(next.IsValid(), "invalid address")
	chain.Emit("ScannerChanged", "from", scanner.String(), "to", next.String())
	scanner = next
}

// SubmitForScan queues a package for scanning (D17: Pro tokens get no ✓
// until they are submitted and pass). Anyone can submit; it is a direct call
// to this realm.
func SubmitForScan(cur realm, pkgPath string) {
	assert(strings.HasPrefix(pkgPath, "gno.land/"), "pkgPath must start with gno.land/")
	queue.Set(pkgPath, cur.Previous().Address().String())
	if a, ok := attestations.Get(pkgPath).(*Attestation); ok {
		a.Submissions++
	}
	chain.Emit("SubmitForScan", "pkgpath", pkgPath, "by", cur.Previous().Address().String())
}

// RecordAttestation stores a scan result (scanner only). The label is
// recomputed from the score; critical findings force HONEYPOT/0.
func RecordAttestation(cur realm, pkgPath, codeHash string, scoreValue int, critical bool, ruleVersion, findings string, height int64) {
	onlyScanner(cur)
	assert(pkgPath != "" && codeHash != "", "pkgPath and codeHash are required")
	assert(scoreValue >= 0 && scoreValue <= 100, "score must be 0..100")
	if critical {
		scoreValue = 0
	}
	a := &Attestation{
		PkgPath:     pkgPath,
		CodeHash:    codeHash,
		Score:       scoreValue,
		Label:       score.LabelFor(scoreValue, critical),
		RuleVersion: ruleVersion,
		Findings:    findings,
		Height:      height,
	}
	if old, ok := attestations.Get(pkgPath).(*Attestation); ok {
		a.Submissions = old.Submissions
	}
	attestations.Set(pkgPath, a)
	queue.Remove(pkgPath)
	chain.Emit("Attest", "pkgpath", pkgPath, "codehash", codeHash, "score", strconv.Itoa(a.Score), "label", a.Label, "rules", ruleVersion)
}

// Revoke invalidates an attestation, e.g. when the code hash changed.
func Revoke(cur realm, pkgPath, reason string) {
	onlyScanner(cur)
	a, ok := attestations.Get(pkgPath).(*Attestation)
	assert(ok, "no attestation for "+pkgPath)
	a.Revoked = true
	chain.Emit("Revoke", "pkgpath", pkgPath, "reason", reason)
}

// Get returns the attestation for pkgPath.
func Get(pkgPath string) (Attestation, bool) {
	a, ok := attestations.Get(pkgPath).(*Attestation)
	if !ok {
		return Attestation{}, false
	}
	return *a, true
}

// IsVerified reports whether pkgPath currently holds ✓ Tapster Verified.
// Read-only, no crossing: any realm can import this package and call it.
func IsVerified(pkgPath string) bool {
	a, ok := Get(pkgPath)
	return ok && !a.Revoked && a.Label == score.LabelVerified
}

// IsVerifiedHash is IsVerified plus a code-hash match.
func IsVerifiedHash(pkgPath, codeHash string) bool {
	a, ok := Get(pkgPath)
	return ok && !a.Revoked && a.Label == score.LabelVerified && a.CodeHash == codeHash
}

// Score returns (score, label). Unknown or revoked ⇒ (0, "UNRATED").
func Score(pkgPath string) (int, string) {
	a, ok := Get(pkgPath)
	if !ok || a.Revoked {
		return 0, score.LabelNone
	}
	return a.Score, a.Label
}

// Count returns the number of attestations.
func Count() int { return attestations.Size() }
