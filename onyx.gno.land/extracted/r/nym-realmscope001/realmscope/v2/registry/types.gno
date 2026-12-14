package registry

import "strings"

const (
	MaxSummaryLen = 240
	MaxPkgPathLen = 160
	MaxPageSize   = 50
)

const (
	EventAuditSubmitted = "AuditSubmitted"
	EventAuditEndorsed  = "AuditEndorsed"
	EventAuditDisputed  = "AuditDisputed"
)

// AuditRecord stores an immutable on-chain security & blast-radius attestation
// for a Gno realm or package.
type AuditRecord struct {
	ID           uint64
	TargetPkg    string
	SourceHash   string
	Score        int
	Grade        string
	HighCount    int
	MediumCount  int
	DepCount     int
	BlastScore   int
	BlastTier    string
	Summary      string
	Auditor      address
	BlockHeight  int64
	Endorsements int
	Disputes     int
}

// RegistryStats summarizes global registry health.
type RegistryStats struct {
	TotalAudits       int
	UniqueRealms      int
	TotalEndorsements int
	TotalDisputes     int
	AverageScore      int
	AverageBlastScore int
}

// ComputeGrade derives the deterministic letter grade from score and high/critical count.
func ComputeGrade(score int, highCount int) string {
	if score >= 90 && highCount == 0 {
		return "A"
	}
	if score >= 80 && highCount <= 1 {
		return "B"
	}
	if score >= 65 {
		return "C"
	}
	if score >= 50 {
		return "D"
	}
	return "F"
}

// ComputeBlastTier classifies a 0..100 blast-radius score into a human-readable tier.
func ComputeBlastTier(blastScore int) string {
	if blastScore >= 75 {
		return "CRITICAL"
	}
	if blastScore >= 50 {
		return "HIGH"
	}
	if blastScore >= 25 {
		return "MEDIUM"
	}
	return "LOW"
}

func validateTargetPkg(pkg string) string {
	clean := strings.TrimSpace(pkg)
	if clean == "" {
		return "targetPkg must not be empty"
	}
	if len(clean) > MaxPkgPathLen {
		return "targetPkg exceeds maximum length"
	}
	if !strings.HasPrefix(clean, "gno.land/r/") && !strings.HasPrefix(clean, "gno.land/p/") {
		return "targetPkg must start with gno.land/r/ or gno.land/p/"
	}
	return ""
}

func validateSourceHash(hash string) string {
	clean := strings.TrimSpace(hash)
	if len(clean) < 8 || len(clean) > 64 {
		return "sourceHash must be 8..64 hex characters"
	}
	for i := 0; i < len(clean); i++ {
		c := clean[i]
		isHex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !isHex {
			return "sourceHash must contain only hex characters"
		}
	}
	return ""
}

func padUint64Key(id uint64) string {
	// Fixed-width 20-digit decimal key preserves lexicographical ordering in AVL trees.
	buf := make([]byte, 20)
	v := id
	for i := 19; i >= 0; i-- {
		buf[i] = byte('0' + (v % 10))
		v /= 10
	}
	return string(buf)
}

func svgEscape(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	s = strings.ReplaceAll(s, ">", "&gt;")
	s = strings.ReplaceAll(s, `"`, "&quot;")
	return s
}
