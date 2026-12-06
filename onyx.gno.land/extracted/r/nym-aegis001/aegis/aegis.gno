package aegis

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxRealmPathLen     = 256
	maxVersionLen       = 64
	maxDisputeReasonLen = 512
	sha256HexLen        = 64
)

// Attestation represents a single on-chain Aegis security audit attestation.
type Attestation struct {
	ID           uint64
	RealmPath    string
	SourceHash   string
	Score        int
	Grade        string
	Critical     int
	High         int
	Medium       int
	Low          int
	Info         int
	AegisVersion string
	Auditor      address
	BlockHeight  int64
	Endorsements int
	Disputes     int
}

// DisputeRecord captures a community dispute raised against a realm attestation.
type DisputeRecord struct {
	RealmPath     string
	AttestationID uint64
	Disputer      address
	Reason        string
	BlockHeight   int64
}

var (
	// latestByRealm maps normalized realmPath -> *Attestation.
	latestByRealm = avl.NewTree()

	// history maps zero-padded attestation ID -> *Attestation.
	history = avl.NewTree()

	// endorsements maps "<realmPath>|<caller>" -> uint64 (attestation ID).
	endorsements = avl.NewTree()

	// disputes maps "<realmPath>|<caller>" -> *DisputeRecord.
	disputes = avl.NewTree()

	// totalAttestations is the monotonic counter for attestation IDs.
	totalAttestations uint64
)

// Publish records a new on-chain security attestation for realmPath and returns
// its sequential attestation ID.
func Publish(
	cur realm,
	realmPath string,
	sourceHash string,
	score int,
	critical int,
	high int,
	medium int,
	low int,
	info int,
	aegisVersion string,
) uint64 {
	caller := cur.Previous().Address()
	if caller == "" {
		panic("aegis: caller address required")
	}

	normPath := normalizeRealmPath(realmPath)
	validateRealmPath(normPath)

	normHash := strings.ToLower(strings.TrimSpace(sourceHash))
	validateSourceHash(normHash)

	if score < 0 || score > 100 {
		panic("aegis: score must be between 0 and 100")
	}
	if critical < 0 || high < 0 || medium < 0 || low < 0 || info < 0 {
		panic("aegis: finding counts must be non-negative")
	}

	cleanVersion := strings.TrimSpace(aegisVersion)
	validateVersion(cleanVersion)

	totalAttestations++
	id := totalAttestations

	att := &Attestation{
		ID:           id,
		RealmPath:    normPath,
		SourceHash:   normHash,
		Score:        score,
		Grade:        computeGrade(score),
		Critical:     critical,
		High:         high,
		Medium:       medium,
		Low:          low,
		Info:         info,
		AegisVersion: cleanVersion,
		Auditor:      caller,
		BlockHeight:  runtime.ChainHeight(),
		Endorsements: 0,
		Disputes:     0,
	}

	latestByRealm.Set(normPath, att)
	history.Set(padUint64(id), att)

	chain.Emit(
		"AegisAttestationPublished",
		"id", strconv.FormatUint(id, 10),
		"realm_path", normPath,
		"source_hash", normHash,
		"score", strconv.Itoa(score),
		"grade", att.Grade,
		"auditor", caller.String(),
		"aegis_version", cleanVersion,
	)

	return id
}

// Endorse records a caller's endorsement on the latest attestation for realmPath.
// The original auditor cannot self-endorse, and each caller may endorse a realm once.
func Endorse(cur realm, realmPath string) {
	caller := cur.Previous().Address()
	if caller == "" {
		panic("aegis: caller address required")
	}

	normPath := normalizeRealmPath(realmPath)
	att := getLatestAttestation(normPath)
	if att == nil {
		panic("aegis: no attestation found for realm")
	}
	if att.Auditor == caller {
		panic("aegis: auditor cannot endorse own attestation")
	}

	voteKey := voteCompositeKey(normPath, caller)
	if endorsements.Has(voteKey) {
		panic("aegis: caller already endorsed this realm")
	}

	endorsements.Set(voteKey, att.ID)
	att.Endorsements++

	chain.Emit(
		"AegisAttestationEndorsed",
		"id", strconv.FormatUint(att.ID, 10),
		"realm_path", normPath,
		"endorser", caller.String(),
		"endorsements", strconv.Itoa(att.Endorsements),
	)
}

// Dispute records a caller's dispute with a bounded non-empty reason against
// the latest attestation for realmPath. Each caller may dispute a realm once.
func Dispute(cur realm, realmPath string, reason string) {
	caller := cur.Previous().Address()
	if caller == "" {
		panic("aegis: caller address required")
	}

	normPath := normalizeRealmPath(realmPath)
	att := getLatestAttestation(normPath)
	if att == nil {
		panic("aegis: no attestation found for realm")
	}

	cleanReason := strings.TrimSpace(reason)
	if cleanReason == "" {
		panic("aegis: dispute reason must not be empty")
	}
	if len(cleanReason) > maxDisputeReasonLen {
		panic("aegis: dispute reason exceeds maximum length")
	}

	voteKey := voteCompositeKey(normPath, caller)
	if disputes.Has(voteKey) {
		panic("aegis: caller already disputed this realm")
	}

	rec := &DisputeRecord{
		RealmPath:     normPath,
		AttestationID: att.ID,
		Disputer:      caller,
		Reason:        cleanReason,
		BlockHeight:   runtime.ChainHeight(),
	}

	disputes.Set(voteKey, rec)
	att.Disputes++

	chain.Emit(
		"AegisAttestationDisputed",
		"id", strconv.FormatUint(att.ID, 10),
		"realm_path", normPath,
		"disputer", caller.String(),
		"disputes", strconv.Itoa(att.Disputes),
	)
}

// GetLatest returns a structured JSON summary of the latest attestation for
// realmPath, or an empty string if no attestation exists.
func GetLatest(realmPath string) string {
	normPath := normalizeRealmPath(realmPath)
	att := getLatestAttestation(normPath)
	if att == nil {
		return ""
	}
	return formatAttestationJSON(att)
}

// Count returns the number of unique realms with an active attestation.
func Count() int {
	return latestByRealm.Size()
}

// HistoryCount returns the total number of attestations ever published.
func HistoryCount() int {
	return history.Size()
}

func getLatestAttestation(normPath string) *Attestation {
	if normPath == "" {
		return nil
	}
	raw := latestByRealm.Get(normPath)
	if raw == nil {
		return nil
	}
	att, ok := raw.(*Attestation)
	if !ok {
		return nil
	}
	return att
}

func normalizeRealmPath(path string) string {
	p := strings.TrimSpace(path)
	p = strings.TrimSuffix(p, "/")
	return p
}

func validateRealmPath(path string) {
	if path == "" {
		panic("aegis: realmPath must not be empty")
	}
	if len(path) > maxRealmPathLen {
		panic("aegis: realmPath exceeds maximum length")
	}
	if !strings.HasPrefix(path, "gno.land/r/") && !strings.HasPrefix(path, "gno.land/p/") {
		panic("aegis: realmPath must start with gno.land/r/ or gno.land/p/")
	}
	if len(path) <= len("gno.land/r/") {
		panic("aegis: realmPath must include package path")
	}
	if strings.Contains(path, "..") {
		panic("aegis: realmPath must not contain '..'")
	}
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c <= ' ' || c == '"' || c == '\\' || c == '|' || c == '\x7f' {
			panic("aegis: realmPath contains invalid character")
		}
	}
}

func validateSourceHash(hash string) {
	if len(hash) != sha256HexLen {
		panic("aegis: sourceHash must be a 64-character hex SHA-256 digest")
	}
	for i := 0; i < len(hash); i++ {
		c := hash[i]
		isDigit := c >= '0' && c <= '9'
		isHex := c >= 'a' && c <= 'f'
		if !isDigit && !isHex {
			panic("aegis: sourceHash must contain only hexadecimal characters")
		}
	}
}

func validateVersion(ver string) {
	if ver == "" {
		panic("aegis: aegisVersion must not be empty")
	}
	if len(ver) > maxVersionLen {
		panic("aegis: aegisVersion exceeds maximum length")
	}
	for i := 0; i < len(ver); i++ {
		c := ver[i]
		if c < ' ' || c == '"' || c == '\\' || c == '\x7f' {
			panic("aegis: aegisVersion contains invalid character")
		}
	}
}

func computeGrade(score int) string {
	switch {
	case score >= 90:
		return "A"
	case score >= 80:
		return "B"
	case score >= 70:
		return "C"
	case score >= 60:
		return "D"
	default:
		return "F"
	}
}

func voteCompositeKey(normPath string, caller address) string {
	return normPath + "|" + caller.String()
}

func padUint64(n uint64) string {
	s := strconv.FormatUint(n, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func formatAttestationJSON(att *Attestation) string {
	return ufmt.Sprintf(
		`{"id":%d,"realm_path":"%s","source_hash":"%s","score":%d,"grade":"%s","critical":%d,"high":%d,"medium":%d,"low":%d,"info":%d,"aegis_version":"%s","auditor":"%s","block_height":%d,"endorsements":%d,"disputes":%d}`,
		att.ID,
		att.RealmPath,
		att.SourceHash,
		att.Score,
		att.Grade,
		att.Critical,
		att.High,
		att.Medium,
		att.Low,
		att.Info,
		att.AegisVersion,
		att.Auditor.String(),
		att.BlockHeight,
		att.Endorsements,
		att.Disputes,
	)
}
