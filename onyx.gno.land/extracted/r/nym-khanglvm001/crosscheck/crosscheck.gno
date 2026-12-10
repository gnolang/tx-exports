// Package crosscheck is an on-chain smart-contract security audit attestation
// registry for Gno.land realms and pure packages.
//
// Auditors and CI pipelines publish deterministic SHA-256 source and report
// digests with severity counts and Onyx storage deposit estimates. Peer
// auditors can co-sign (endorse) active reports, and original auditors can
// revoke superseded reports.
package crosscheck

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-khanglvm001/auditcheck/v0"
)

const (
	ErrNoCoins       = "crosscheck: this function does not accept coins"
	ErrNotFound      = "crosscheck: attestation not found"
	maxFallbackScan  = 50
)

var (
	selfPath          = unsafe.CurrentRealm().PkgPath()
	reports           avl.Tree // padded id -> *auditcheck.Report
	byRealm           avl.Tree // pkgPath + "|" + padded id -> *auditcheck.Report
	latestByRealm     avl.Tree // pkgPath -> *auditcheck.Report (most recent active)
	byAuditor         avl.Tree // auditor + "|" + padded id -> *auditcheck.Report
	lastID            int
	activeCount       int
	revokedCount      int
	endorsementCount  int
)

// SubmitAttestation publishes a verifiable audit attestation for a Gno realm or
// pure package and returns the new attestation ID.
//
// Uses cur.Previous().Address() for caller authentication so direct EOA
// auditors and DAO/multisig realms can attest without confused-deputy exposure.
func SubmitAttestation(
	cur realm,
	pkgPath, sourceHash, reportHash, toolVersion string,
	critical, high, medium, low int,
	storageBytes int64,
	summary string,
) int {
	prev := cur.Previous()
	noCoins(prev.IsUserCall())

	r, err := auditcheck.NewReport(auditcheck.Params{
		ID:          lastID + 1,
		PkgPath:     pkgPath,
		SourceHash:  sourceHash,
		ReportHash:  reportHash,
		ToolVersion: toolVersion,
		Counts: auditcheck.SeverityCounts{
			Critical: critical,
			High:     high,
			Medium:   medium,
			Low:      low,
		},
		StorageBytes: storageBytes,
		Summary:      summary,
		Auditor:      prev.Address(),
		Now:          time.Now(),
	})
	must(err)
	must(r.CheckInvariants())

	lastID = r.ID
	k := padID(r.ID)
	reports.Set(k, r)
	byRealm.Set(r.PkgPath+"|"+k, r)
	byAuditor.Set(r.Auditor.String()+"|"+k, r)
	latestByRealm.Set(r.PkgPath, r)
	activeCount++

	chain.Emit("AttestationSubmitted",
		"id", strconv.Itoa(r.ID),
		"pkg_path", r.PkgPath,
		"grade", r.Grade(),
		"auditor", r.Auditor.String(),
		"report_hash", r.ReportHash,
	)
	return r.ID
}

// RevokeAttestation marks an attestation as revoked. Only the original auditor
// address that submitted the attestation may revoke it.
func RevokeAttestation(cur realm, id int, reason string) {
	prev := cur.Previous()
	noCoins(prev.IsUserCall())
	if len(reason) > auditcheck.MaxReasonLen {
		panic(auditcheck.ErrReasonTooLong.Error())
	}

	r := mustGet(id)
	must(r.Revoke(prev.Address(), reason, time.Now()))
	must(r.CheckInvariants())

	activeCount--
	revokedCount++
	refreshLatestForRealm(r.PkgPath)

	chain.Emit("AttestationRevoked",
		"id", strconv.Itoa(r.ID),
		"pkg_path", r.PkgPath,
		"auditor", prev.Address().String(),
	)
}

// EndorseAttestation records a peer auditor co-signature on an active report.
// Self-endorsement and duplicate endorsement are rejected.
func EndorseAttestation(cur realm, id int) {
	prev := cur.Previous()
	noCoins(prev.IsUserCall())

	r := mustGet(id)
	must(r.Endorse(prev.Address()))
	must(r.CheckInvariants())

	endorsementCount++

	chain.Emit("AttestationEndorsed",
		"id", strconv.Itoa(r.ID),
		"pkg_path", r.PkgPath,
		"endorser", prev.Address().String(),
		"endorsements", strconv.Itoa(len(r.Endorsers)),
	)
}

// GetReport returns the attestation with the given ID, or nil if not found.
func GetReport(id int) *auditcheck.Report {
	r, ok := getReport(id)
	if !ok {
		return nil
	}
	return r
}

// GetLatestReport returns the most recent active attestation for pkgPath, or nil.
func GetLatestReport(pkgPath string) *auditcheck.Report {
	raw := latestByRealm.Get(strings.TrimSpace(pkgPath))
	if raw == nil {
		return nil
	}
	return raw.(*auditcheck.Report)
}

// AttestationCount returns the total number of submitted attestations.
func AttestationCount() int {
	return reports.Size()
}

// Stats returns aggregate registry counts.
func Stats() (total, active, revoked, realms, endorsements int) {
	return reports.Size(), activeCount, revokedCount, latestByRealm.Size(), endorsementCount
}

func refreshLatestForRealm(pkgPath string) {
	prefix := pkgPath + "|"
	var found *auditcheck.Report
	scanned := 0
	byRealm.ReverseIterate(prefix, prefix+"\xff", func(_ string, raw any) bool {
		r := raw.(*auditcheck.Report)
		scanned++
		if !r.Revoked {
			found = r
			return true
		}
		return scanned >= maxFallbackScan
	})
	if found != nil {
		latestByRealm.Set(pkgPath, found)
	} else {
		latestByRealm.Remove(pkgPath)
	}
}

func noCoins(userCall bool) {
	if userCall && len(unsafe.OriginSend()) > 0 {
		panic(ErrNoCoins)
	}
}

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func padID(id int) string {
	s := strconv.Itoa(id)
	if len(s) >= 10 {
		return s
	}
	return strings.Repeat("0", 10-len(s)) + s
}

func getReport(id int) (*auditcheck.Report, bool) {
	if id < 1 {
		return nil, false
	}
	raw := reports.Get(padID(id))
	if raw == nil {
		return nil, false
	}
	return raw.(*auditcheck.Report), true
}

func mustGet(id int) *auditcheck.Report {
	r, ok := getReport(id)
	if !ok {
		panic(ErrNotFound)
	}
	return r
}
