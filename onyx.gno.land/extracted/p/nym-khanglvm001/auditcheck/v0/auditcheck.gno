// Package auditcheck defines pure, reusable security audit attestation types,
// grading logic, SHA-256 digest validation, pagination helpers, and Markdown
// sanitization for Gno realms. It imports no realm or banker packages.
package auditcheck

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

const (
	MaxPkgPathLen     = 160
	MaxToolVersionLen = 32
	MaxSummaryLen     = 240
	MaxReasonLen      = 180
	MaxEndorsers      = 32
	MaxFindingCount   = 100000
	DigestHexLen      = 64
	OnyxUgnotPerByte  = int64(100)
	maxInt64          = int64(^uint64(0) >> 1)
)

var (
	ErrInvalidPkgPath      = errors.New("auditcheck: package path must start with gno.land/r/ or gno.land/p/")
	ErrInvalidDigest       = errors.New("auditcheck: digest must be 64 lowercase hex characters")
	ErrInvalidToolVersion  = errors.New("auditcheck: invalid tool version")
	ErrInvalidCounts       = errors.New("auditcheck: severity counts must be non-negative")
	ErrInvalidStorageBytes = errors.New("auditcheck: storage bytes out of range")
	ErrSummaryTooLong      = errors.New("auditcheck: summary exceeds maximum length")
	ErrReasonTooLong       = errors.New("auditcheck: revoke reason exceeds maximum length")
	ErrInvalidAuditor      = errors.New("auditcheck: invalid auditor address")
	ErrNotAuditor          = errors.New("auditcheck: only the original auditor can revoke")
	ErrAlreadyRevoked      = errors.New("auditcheck: attestation is already revoked")
	ErrSelfEndorse         = errors.New("auditcheck: auditor cannot endorse own attestation")
	ErrAlreadyEndorsed     = errors.New("auditcheck: address already endorsed this attestation")
	ErrEndorserLimit       = errors.New("auditcheck: maximum endorser limit reached")
	ErrInvalidEndorser     = errors.New("auditcheck: invalid endorser address")
)

// SeverityCounts holds finding counts by severity tier.
type SeverityCounts struct {
	Critical int
	High     int
	Medium   int
	Low      int
}

// Total returns the sum of all severity counts.
func (c SeverityCounts) Total() int {
	return c.Critical + c.High + c.Medium + c.Low
}

// Validate checks that every severity count is within safe bounds.
func (c SeverityCounts) Validate() error {
	if c.Critical < 0 || c.High < 0 || c.Medium < 0 || c.Low < 0 {
		return ErrInvalidCounts
	}
	if c.Critical > MaxFindingCount || c.High > MaxFindingCount ||
		c.Medium > MaxFindingCount || c.Low > MaxFindingCount {
		return ErrInvalidCounts
	}
	return nil
}

// Grade returns A, B, C, D, or F based on severity counts.
func (c SeverityCounts) Grade() string {
	switch {
	case c.Critical > 0:
		return "F"
	case c.High >= 2:
		return "D"
	case c.High == 1:
		return "C"
	case c.Medium > 0:
		return "B"
	default:
		return "A"
	}
}

// Params carries inputs required to construct a validated Report.
type Params struct {
	ID           int
	PkgPath      string
	SourceHash   string
	ReportHash   string
	ToolVersion  string
	Counts       SeverityCounts
	StorageBytes int64
	Summary      string
	Auditor      address
	Now          time.Time
}

// Report is an immutable-core audit attestation record with lifecycle flags
// for revocation and peer auditor endorsements.
type Report struct {
	ID           int
	PkgPath      string
	SourceHash   string
	ReportHash   string
	ToolVersion  string
	Counts       SeverityCounts
	StorageBytes int64
	Summary      string
	Auditor      address
	SubmittedAt  time.Time
	Revoked      bool
	RevokeReason string
	RevokedAt    time.Time
	Endorsers    []address
}

// NewReport validates all fields and returns a canonical Report.
func NewReport(p Params) (*Report, error) {
	pkg := strings.TrimSpace(p.PkgPath)
	if !IsValidPkgPath(pkg) {
		return nil, ErrInvalidPkgPath
	}
	srcHash := strings.ToLower(strings.TrimSpace(p.SourceHash))
	repHash := strings.ToLower(strings.TrimSpace(p.ReportHash))
	if !IsValidDigest(srcHash) || !IsValidDigest(repHash) {
		return nil, ErrInvalidDigest
	}
	ver := strings.TrimSpace(p.ToolVersion)
	if !IsValidToolVersion(ver) {
		return nil, ErrInvalidToolVersion
	}
	if err := p.Counts.Validate(); err != nil {
		return nil, err
	}
	if p.StorageBytes < 0 || p.StorageBytes > maxInt64/OnyxUgnotPerByte {
		return nil, ErrInvalidStorageBytes
	}
	summary := strings.TrimSpace(p.Summary)
	if len(summary) > MaxSummaryLen {
		return nil, ErrSummaryTooLong
	}
	if !p.Auditor.IsValid() {
		return nil, ErrInvalidAuditor
	}

	r := &Report{
		ID:           p.ID,
		PkgPath:      pkg,
		SourceHash:   srcHash,
		ReportHash:   repHash,
		ToolVersion:  ver,
		Counts:       p.Counts,
		StorageBytes: p.StorageBytes,
		Summary:      summary,
		Auditor:      p.Auditor,
		SubmittedAt:  p.Now,
	}
	return r, nil
}

// Grade returns the computed A-F security grade.
func (r *Report) Grade() string {
	return r.Counts.Grade()
}

// Status returns "active" or "revoked".
func (r *Report) Status() string {
	if r.Revoked {
		return "revoked"
	}
	return "active"
}

// DeployDepositUgnot returns the Onyx storage deposit estimate at 100 ugnot/byte.
func (r *Report) DeployDepositUgnot() int64 {
	if r.StorageBytes <= 0 || r.StorageBytes > maxInt64/OnyxUgnotPerByte {
		return 0
	}
	return r.StorageBytes * OnyxUgnotPerByte
}

// HasEndorser reports whether a has already endorsed this report.
func (r *Report) HasEndorser(a address) bool {
	for _, e := range r.Endorsers {
		if e == a {
			return true
		}
	}
	return false
}

// Endorse records a peer auditor co-signature.
func (r *Report) Endorse(endorser address) error {
	if !endorser.IsValid() {
		return ErrInvalidEndorser
	}
	if r.Revoked {
		return ErrAlreadyRevoked
	}
	if endorser == r.Auditor {
		return ErrSelfEndorse
	}
	if r.HasEndorser(endorser) {
		return ErrAlreadyEndorsed
	}
	if len(r.Endorsers) >= MaxEndorsers {
		return ErrEndorserLimit
	}
	r.Endorsers = append(r.Endorsers, endorser)
	return nil
}

// Revoke marks the attestation revoked when called by the original auditor.
func (r *Report) Revoke(caller address, reason string, now time.Time) error {
	if caller != r.Auditor {
		return ErrNotAuditor
	}
	if r.Revoked {
		return ErrAlreadyRevoked
	}
	clean := strings.TrimSpace(reason)
	if len(clean) > MaxReasonLen {
		return ErrReasonTooLong
	}
	r.Revoked = true
	r.RevokeReason = clean
	r.RevokedAt = now
	return nil
}

// CheckInvariants validates report state integrity.
func (r *Report) CheckInvariants() error {
	if !IsValidPkgPath(r.PkgPath) {
		return ErrInvalidPkgPath
	}
	if !IsValidDigest(r.SourceHash) || !IsValidDigest(r.ReportHash) {
		return ErrInvalidDigest
	}
	if err := r.Counts.Validate(); err != nil {
		return err
	}
	if r.StorageBytes < 0 || r.StorageBytes > maxInt64/OnyxUgnotPerByte {
		return ErrInvalidStorageBytes
	}
	if len(r.Summary) > MaxSummaryLen {
		return ErrSummaryTooLong
	}
	if len(r.Endorsers) > MaxEndorsers {
		return ErrEndorserLimit
	}
	for _, e := range r.Endorsers {
		if e == r.Auditor {
			return ErrSelfEndorse
		}
	}
	return nil
}

// IsValidDigest returns true when s is exactly 64 lowercase hexadecimal chars.
func IsValidDigest(s string) bool {
	if len(s) != DigestHexLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		isHex := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
		if !isHex {
			return false
		}
	}
	return true
}

// IsValidPkgPath validates a canonical Gno realm or pure package path.
func IsValidPkgPath(s string) bool {
	if len(s) < 12 || len(s) > MaxPkgPathLen {
		return false
	}
	if !strings.HasPrefix(s, "gno.land/r/") && !strings.HasPrefix(s, "gno.land/p/") {
		return false
	}
	if strings.Contains(s, "..") || strings.Contains(s, "//") || strings.HasSuffix(s, "/") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '/' || c == '.' || c == '-' || c == '_'
		if !ok {
			return false
		}
	}
	return true
}

// IsValidToolVersion validates a version string like "0.1.0" or "v1.2.3-rc.1".
func IsValidToolVersion(s string) bool {
	if len(s) == 0 || len(s) > MaxToolVersionLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_' || c == '+'
		if !ok {
			return false
		}
	}
	return true
}

// PageWindow describes a bounded pagination slice for avl.Tree queries.
type PageWindow struct {
	Page     int
	PageSize int
	Offset   int
	Limit    int
}

// NormalizePage clamps page (>= 1) and pageSize (1..maxSize) and computes offset.
func NormalizePage(page, pageSize, defaultSize, maxSize int) PageWindow {
	if defaultSize < 1 {
		defaultSize = 20
	}
	if maxSize < defaultSize {
		maxSize = defaultSize
	}
	if page < 1 {
		page = 1
	}
	if pageSize < 1 {
		pageSize = defaultSize
	}
	if pageSize > maxSize {
		pageSize = maxSize
	}
	offset := (page - 1) * pageSize
	return PageWindow{
		Page:     page,
		PageSize: pageSize,
		Offset:   offset,
		Limit:    pageSize,
	}
}

// ParsePageQuery extracts page and size parameters from a gnoweb query string (e.g. "page=2&size=10").
func ParsePageQuery(query string, defaultSize, maxSize int) PageWindow {
	page := 1
	size := defaultSize
	if query != "" {
		for _, part := range strings.Split(query, "&") {
			kv := strings.SplitN(part, "=", 2)
			if len(kv) != 2 {
				continue
			}
			switch kv[0] {
			case "page":
				if v, err := strconv.Atoi(kv[1]); err == nil && v >= 1 {
					page = v
				}
			case "size":
				if v, err := strconv.Atoi(kv[1]); err == nil && v >= 1 {
					size = v
				}
			}
		}
	}
	return NormalizePage(page, size, defaultSize, maxSize)
}
