package onyxforge2

import (
	"chain/runtime"
	"sort"
	"strconv"
	"strings"
)

type ReleaseRecord struct {
	Name        string
	Version     string
	RepoURL     string
	ArtifactSHA string
	Publisher   address
	BlockHeight int64
	RiskScore   int
	Auditor     address
	AuditNotes  string
	VerifyCount int
}

var (
	admin         address
	records       map[string]*ReleaseRecord
	names         []string
	totalReleases int
	totalAudits   int
	totalChecks   int
)

func init() {
	records = make(map[string]*ReleaseRecord)
	names = make([]string, 0)
}

func RegisterRelease(cur realm, name, version, repoURL, artifactSHA string) {
	caller := runtime.OriginCaller()
	if admin == "" {
		admin = caller
	}
	name = strings.TrimSpace(name)
	version = strings.TrimSpace(version)
	artifactSHA = strings.TrimSpace(artifactSHA)
	if len(name) < 2 || len(version) == 0 || len(artifactSHA) < 16 {
		panic("invalid release parameters")
	}
	if rec, ok := records[name]; ok {
		if rec.Publisher != caller && caller != admin {
			panic("unauthorized publisher")
		}
		rec.Version = version
		rec.RepoURL = repoURL
		rec.ArtifactSHA = artifactSHA
		rec.BlockHeight = runtime.ChainHeight()
		rec.RiskScore = -1
		rec.AuditNotes = "Pending re-audit after version bump"
		totalReleases++
		return
	}
	records[name] = &ReleaseRecord{
		Name:        name,
		Version:     version,
		RepoURL:     repoURL,
		ArtifactSHA: artifactSHA,
		Publisher:   caller,
		BlockHeight: runtime.ChainHeight(),
		RiskScore:   -1,
		AuditNotes:  "Awaiting security attestation",
		VerifyCount: 0,
	}
	names = append(names, name)
	sort.Strings(names)
	totalReleases++
}

func SubmitAudit(cur realm, name string, riskScore int, notes string) {
	caller := runtime.OriginCaller()
	if riskScore < 0 || riskScore > 100 {
		panic("riskScore must be 0..100")
	}
	rec, ok := records[name]
	if !ok {
		panic("package not found")
	}
	rec.RiskScore = riskScore
	rec.Auditor = caller
	rec.AuditNotes = notes
	totalAudits++
}

func RecordVerification(cur realm, name, expectedSHA string) bool {
	rec, ok := records[name]
	if !ok {
		panic("package not found")
	}
	rec.VerifyCount++
	totalChecks++
	return strings.EqualFold(rec.ArtifactSHA, strings.TrimSpace(expectedSHA))
}

func GetReleaseJSON(name string) string {
	rec, ok := records[name]
	if !ok {
		return "{"found":false}"
	}
	return "{"found":true,"name":"" + rec.Name + "","version":"" + rec.Version + "","sha256":"" + rec.ArtifactSHA + "","publisher":"" + rec.Publisher.String() + "","risk_score":"" + strconv.Itoa(rec.RiskScore) + "","verifications":"" + strconv.Itoa(rec.VerifyCount) + "","notes":"" + rec.AuditNotes + ""}"
}

func Render(path string) string {
	var sb strings.Builder
	sb.WriteString("# OnyxForge - On-Chain Release and Security Attestation Registry\n\n")
	sb.WriteString("Tamper-proof software supply-chain verification on **Gno.land Onyx Testnet**.\n\n")
	sb.WriteString("- **Registered Packages:** " + strconv.Itoa(len(names)) + "\n")
	sb.WriteString("- **Total Releases Published:** " + strconv.Itoa(totalReleases) + "\n")
	sb.WriteString("- **Security Attestations:** " + strconv.Itoa(totalAudits) + "\n")
	sb.WriteString("- **On-Chain Integrity Verifications:** " + strconv.Itoa(totalChecks) + "\n\n")
	if strings.HasPrefix(path, "package/") {
		name := strings.TrimPrefix(path, "package/")
		rec, ok := records[name]
		if !ok {
			sb.WriteString("## Package Not Found: " + name + "\n")
			return sb.String()
		}
		sb.WriteString("## Package: " + rec.Name + " (" + rec.Version + ")\n\n")
		sb.WriteString("- **Publisher:** " + rec.Publisher.String() + "\n")
		sb.WriteString("- **SHA-256 Digest:** " + rec.ArtifactSHA + "\n")
		sb.WriteString("- **Repository:** " + rec.RepoURL + "\n")
		sb.WriteString("- **Risk Score (0-100):** " + strconv.Itoa(rec.RiskScore) + "\n")
		sb.WriteString("- **Audit Notes:** " + rec.AuditNotes + "\n")
		sb.WriteString("- **Verifications:** " + strconv.Itoa(rec.VerifyCount) + "\n")
		return sb.String()
	}
	sb.WriteString("## Verified Releases\n\n")
	if len(names) == 0 {
		sb.WriteString("_No releases published yet._\n")
		return sb.String()
	}
	for _, name := range names {
		rec := records[name]
		status := "PENDING"
		if rec.RiskScore >= 0 {
			status = "AUDITED (Score: " + strconv.Itoa(rec.RiskScore) + "/100)"
		}
		sb.WriteString("### " + rec.Name + " - " + rec.Version + "\n")
		sb.WriteString("- **SHA-256:** " + rec.ArtifactSHA + "\n")
		sb.WriteString("- **Status:** " + status + " - Checks: " + strconv.Itoa(rec.VerifyCount) + "\n")
		sb.WriteString("- **Notes:** " + rec.AuditNotes + "\n\n")
	}
	return sb.String()
}
