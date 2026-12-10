// Package proofgo records verifiable evidence for work delivered by people,
// agents, and teams. Large artifacts stay off-chain; this realm stores their
// hashes, links, and verifier attestations.
package proofgo

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	maxURILength     = 512
	maxSummaryLength = 280
	maxNoteLength    = 280
	maxReasonLength  = 280
)

const (
	EventWorkRegistered      = "ProofGoWorkRegistered"
	EventAttestationRecorded = "ProofGoAttestationRecorded"
	EventAttestationUpdated  = "ProofGoAttestationUpdated"
	EventWorkRevoked         = "ProofGoWorkRevoked"
)

type WorkRecord struct {
	ID                    uint64
	Creator               address
	CreatorPkgPath        string
	ArtifactURI           string
	ArtifactHash          string
	ArtifactHashAlgorithm string
	ArtifactType          string
	EvidenceURI           string
	EvidenceMirrorURIs    string
	EvidenceHash          string
	Summary               string
	CreatedAt             int64
	CreatedHeight         int64
	Revoked               bool
	RevokedReason         string
	ApprovalCount         int
	RejectionCount        int
}

type Attestation struct {
	RecordID        uint64
	Verifier        address
	VerifierPkgPath string
	Approved        bool
	EvidenceURI     string
	EvidenceHash    string
	Note            string
	CreatedAt       int64
	CreatedHeight   int64
	UpdatedAt       int64
	UpdatedHeight   int64
}

var (
	nextRecordID             uint64
	records                  = avl.NewTree() // zero-padded record id -> *WorkRecord
	artifactClaims           = avl.NewTree() // artifact hash + ":" + creator -> uint64 record id
	artifactClaimCounts      = avl.NewTree() // artifact hash -> int claim count
	attestations             = avl.NewTree() // zero-padded record id + ":" + verifier -> *Attestation
	attestationVersions      = avl.NewTree() // record id + ":" + verifier + ":" + version -> *Attestation
	attestationVersionCounts = avl.NewTree() // record id + ":" + verifier -> uint64 version count
	verifierPolicies         = avl.NewTree() // policy owner -> *VerifierPolicy
)

type VerifierPolicy struct {
	Owner         address
	VerifierCSV   string
	Threshold     int
	UpdatedAt     int64
	UpdatedHeight int64
}

func RegisterWork(cur realm, artifactURI, artifactHash, evidenceURI, evidenceHash, summary string) uint64 {
	algorithm, artifactType := inferArtifactType(artifactHash)
	return RegisterWorkWithType(cur, artifactURI, artifactHash, algorithm, artifactType, evidenceURI, evidenceHash, "", summary)
}

func RegisterWorkWithType(cur realm, artifactURI, artifactHash, artifactHashAlgorithm, artifactType, evidenceURI, evidenceHash, evidenceMirrorURIs, summary string) uint64 {
	validateURI(artifactURI, true)
	validateHash(artifactHash)
	validateURI(evidenceURI, false)
	validateOptionalSHA256(evidenceHash)
	validateEvidencePair(evidenceURI, evidenceHash)
	validateLength(summary, maxSummaryLength, "summary")
	validateArtifactMetadata(artifactHashAlgorithm, artifactType)
	validateArtifactHashMetadata(artifactHash, artifactHashAlgorithm, artifactType)
	validateEvidenceMirrors(evidenceMirrorURIs)

	previous := cur.Previous()
	creator := previous.Address()
	claimKey := artifactClaimKey(artifactHash, creator)
	if artifactClaims.Has(claimKey) {
		panic("creator already registered this artifact")
	}
	creatorPkgPath := previous.PkgPath()
	nextRecordID++
	id := nextRecordID
	now := time.Now()
	height := runtime.ChainHeight()

	rec := &WorkRecord{
		ID:                    id,
		Creator:               creator,
		CreatorPkgPath:        creatorPkgPath,
		ArtifactURI:           artifactURI,
		ArtifactHash:          artifactHash,
		ArtifactHashAlgorithm: artifactHashAlgorithm,
		ArtifactType:          artifactType,
		EvidenceURI:           evidenceURI,
		EvidenceMirrorURIs:    evidenceMirrorURIs,
		EvidenceHash:          evidenceHash,
		Summary:               summary,
		CreatedAt:             now.Unix(),
		CreatedHeight:         height,
	}

	key := recordKey(id)
	records.Set(key, rec)
	artifactClaims.Set(claimKey, id)
	artifactClaimCounts.Set(artifactHash, ArtifactClaimCount(artifactHash)+1)

	chain.Emit(
		EventWorkRegistered,
		"record_id", strconv.FormatUint(id, 10),
		"creator", creator.String(),
		"artifact_hash", artifactHash,
	)

	return id
}

func AttestWork(cur realm, recordID uint64, approved bool, evidenceURI, evidenceHash, note string) {
	validateURI(evidenceURI, true)
	validateSHA256(evidenceHash)
	validateLength(note, maxNoteLength, "note")

	rec := mustRecord(recordID)
	if rec.Revoked {
		panic("work record is revoked")
	}

	previous := cur.Previous()
	verifier := previous.Address()
	verifierPkgPath := previous.PkgPath()
	if verifier == rec.Creator {
		panic("creator cannot attest their own work")
	}

	now := time.Now()
	height := runtime.ChainHeight()
	key := attestationKey(recordID, verifier)

	if value := attestations.Get(key); value != nil {
		att := value.(*Attestation)
		previousApproved := att.Approved
		if att.Approved != approved {
			if att.Approved {
				rec.ApprovalCount--
			} else {
				rec.RejectionCount--
			}
			if approved {
				rec.ApprovalCount++
			} else {
				rec.RejectionCount++
			}
		}

		att.VerifierPkgPath = verifierPkgPath
		att.Approved = approved
		att.EvidenceURI = evidenceURI
		att.EvidenceHash = evidenceHash
		att.Note = note
		att.UpdatedAt = now.Unix()
		att.UpdatedHeight = height
		version := appendAttestationVersion(att, height)

		chain.Emit(
			EventAttestationUpdated,
			"record_id", strconv.FormatUint(recordID, 10),
			"verifier", verifier.String(),
			"approved", strconv.FormatBool(approved),
			"previous_approved", strconv.FormatBool(previousApproved),
			"version", strconv.FormatUint(version, 10),
			"evidence_hash", evidenceHash,
		)
		return
	}

	att := &Attestation{
		RecordID:        recordID,
		Verifier:        verifier,
		VerifierPkgPath: verifierPkgPath,
		Approved:        approved,
		EvidenceURI:     evidenceURI,
		EvidenceHash:    evidenceHash,
		Note:            note,
		CreatedAt:       now.Unix(),
		CreatedHeight:   height,
		UpdatedAt:       now.Unix(),
		UpdatedHeight:   height,
	}
	attestations.Set(key, att)
	version := appendAttestationVersion(att, height)
	if approved {
		rec.ApprovalCount++
	} else {
		rec.RejectionCount++
	}

	chain.Emit(
		EventAttestationRecorded,
		"record_id", strconv.FormatUint(recordID, 10),
		"verifier", verifier.String(),
		"approved", strconv.FormatBool(approved),
		"version", strconv.FormatUint(version, 10),
		"evidence_hash", evidenceHash,
	)
}

func RevokeWork(cur realm, recordID uint64, reason string) {
	validateLength(reason, maxReasonLength, "reason")

	rec := mustRecord(recordID)
	caller := cur.Previous().Address()
	if caller != rec.Creator {
		panic("only the creator can revoke a work record")
	}
	if rec.Revoked {
		panic("work record is already revoked")
	}

	rec.Revoked = true
	rec.RevokedReason = reason

	chain.Emit(
		EventWorkRevoked,
		"record_id", strconv.FormatUint(recordID, 10),
		"creator", caller.String(),
	)
}

func GetWork(recordID uint64) (WorkRecord, bool) {
	value := records.Get(recordKey(recordID))
	if value == nil {
		return WorkRecord{}, false
	}
	rec := value.(*WorkRecord)
	return *rec, true
}

// GetWorkByHash is a compatibility helper for consumers of the original
// single-claim API. It returns the first claim in index order, not a canonical
// owner. New consumers must use GetClaimsByHash and evaluate every claim.
func GetWorkByHash(artifactHash string) (WorkRecord, bool) {
	claims := GetClaimsByHash(artifactHash)
	if len(claims) == 0 {
		return WorkRecord{}, false
	}
	return GetWork(claims[0])
}

const maxQueryLimit = 100

// GetWorkJSON returns a bounded structured representation of a work record for
// off-chain verification tools. Render remains human-facing; verifiers should
// use this function instead of parsing Markdown.
func GetWorkJSON(recordID uint64) string {
	rec, ok := GetWork(recordID)
	if !ok {
		return "{\"error\":\"work record not found\"}"
	}
	return "{" +
		"\"id\":" + strconv.FormatUint(rec.ID, 10) +
		",\"creator\":\"" + jsonEscape(rec.Creator.String()) + "\"" +
		",\"creator_pkg_path\":\"" + jsonEscape(rec.CreatorPkgPath) + "\"" +
		",\"artifact_uri\":\"" + jsonEscape(rec.ArtifactURI) + "\"" +
		",\"artifact_hash\":\"" + jsonEscape(rec.ArtifactHash) + "\"" +
		",\"artifact_hash_algorithm\":\"" + jsonEscape(rec.ArtifactHashAlgorithm) + "\"" +
		",\"artifact_type\":\"" + jsonEscape(rec.ArtifactType) + "\"" +
		",\"evidence_uri\":\"" + jsonEscape(rec.EvidenceURI) + "\"" +
		",\"evidence_hash\":\"" + jsonEscape(rec.EvidenceHash) + "\"" +
		",\"evidence_mirror_uris\":\"" + jsonEscape(rec.EvidenceMirrorURIs) + "\"" +
		",\"summary\":\"" + jsonEscape(rec.Summary) + "\"" +
		",\"created_at\":" + strconv.FormatInt(rec.CreatedAt, 10) +
		",\"created_height\":" + strconv.FormatInt(rec.CreatedHeight, 10) +
		",\"approval_count\":" + strconv.Itoa(rec.ApprovalCount) +
		",\"rejection_count\":" + strconv.Itoa(rec.RejectionCount) +
		",\"revoked\":" + strconv.FormatBool(rec.Revoked) +
		"}"
}

func GetClaimsByHash(artifactHash string) []uint64 {
	claims, _ := GetClaimsByHashPage(artifactHash, 0, maxQueryLimit)
	return claims
}

func GetClaimsByHashPage(artifactHash string, offset, limit int) ([]uint64, int) {
	validatePagination(offset, limit)
	claims := []uint64{}
	seen := 0
	prefix := artifactClaimPrefix(artifactHash)
	artifactClaims.Iterate(prefix, artifactHash+";", func(_ string, value any) bool {
		if seen < offset {
			seen++
			return false
		}
		if len(claims) >= limit {
			return true
		}
		claims = append(claims, value.(uint64))
		seen++
		return false
	})
	return claims, seen
}

// GetAttestationsPage returns a bounded page of current attestations as
// values. Consumers that need complete trusted-stat calculations can iterate
// pages without one unbounded cross-realm call.
func GetAttestationsPage(recordID uint64, offset, limit int) ([]Attestation, int) {
	validatePagination(offset, limit)
	items := []Attestation{}
	seen := 0
	prefix := recordKey(recordID) + ":"
	attestations.Iterate(prefix, recordKey(recordID)+";", func(_ string, value any) bool {
		if seen < offset {
			seen++
			return false
		}
		if len(items) >= limit {
			return true
		}
		att := value.(*Attestation)
		items = append(items, *att)
		seen++
		return false
	})
	return items, seen
}

func ArtifactClaimCount(artifactHash string) int {
	value := artifactClaimCounts.Get(artifactHash)
	if value == nil {
		return 0
	}
	return value.(int)
}

func appendAttestationVersion(att *Attestation, height int64) uint64 {
	base := attestationBaseKey(att.RecordID, att.Verifier)
	count := uint64(0)
	if value := attestationVersionCounts.Get(base); value != nil {
		count = value.(uint64)
	}
	count++
	version := &Attestation{
		RecordID:        att.RecordID,
		Verifier:        att.Verifier,
		VerifierPkgPath: att.VerifierPkgPath,
		Approved:        att.Approved,
		EvidenceURI:     att.EvidenceURI,
		EvidenceHash:    att.EvidenceHash,
		Note:            att.Note,
		CreatedAt:       att.CreatedAt,
		CreatedHeight:   att.CreatedHeight,
		UpdatedAt:       att.UpdatedAt,
		UpdatedHeight:   height,
	}
	attestationVersions.Set(base+":"+recordKey(count), version)
	attestationVersionCounts.Set(base, count)
	return count
}

func GetAttestationVersionCount(recordID uint64, verifier address) uint64 {
	value := attestationVersionCounts.Get(attestationBaseKey(recordID, verifier))
	if value == nil {
		return 0
	}
	return value.(uint64)
}

func GetAttestationVersion(recordID uint64, verifier address, version uint64) (Attestation, bool) {
	if version == 0 {
		return Attestation{}, false
	}
	value := attestationVersions.Get(attestationBaseKey(recordID, verifier) + ":" + recordKey(version))
	if value == nil {
		return Attestation{}, false
	}
	att := value.(*Attestation)
	return *att, true
}

func SetVerifierPolicy(cur realm, verifierCSV string, threshold int) {
	if threshold <= 0 {
		panic("threshold must be positive")
	}
	if verifierCSV == "" {
		panic("verifier list is required")
	}
	validateLength(verifierCSV, 4096, "verifier list")
	validateVerifierCSV(verifierCSV)
	owner := cur.Previous().Address()
	count := verifierCSVCount(verifierCSV)
	if threshold > count {
		panic("threshold exceeds verifier count")
	}
	verifierPolicies.Set(owner.String(), &VerifierPolicy{Owner: owner, VerifierCSV: verifierCSV, Threshold: threshold, UpdatedAt: time.Now().Unix(), UpdatedHeight: runtime.ChainHeight()})
}

func GetVerifierPolicy(owner address) (VerifierPolicy, bool) {
	value := verifierPolicies.Get(owner.String())
	if value == nil {
		return VerifierPolicy{}, false
	}
	policy := value.(*VerifierPolicy)
	return *policy, true
}

// TrustedStatsPage evaluates one bounded page of current attestations against
// a verifier policy. Exact policy evaluation may require multiple calls; use
// thresholdMet only when complete is true. This deliberately avoids an
// unbounded query whose cost is controlled by attestation spam.
func TrustedStatsPage(recordID uint64, policyOwner address, offset, limit int) (approvals, rejections, threshold int, thresholdMet bool, scanned int, complete bool) {
	validatePagination(offset, limit)
	policy, ok := GetVerifierPolicy(policyOwner)
	if !ok {
		return 0, 0, 0, false, 0, true
	}
	threshold = policy.Threshold
	complete = true
	processed := 0
	prefix := recordKey(recordID) + ":"
	attestations.Iterate(prefix, recordKey(recordID)+";", func(_ string, value any) bool {
		if processed >= offset+limit {
			complete = false
			return true
		}
		if processed >= offset {
			att := value.(*Attestation)
			if csvContains(policy.VerifierCSV, att.Verifier.String()) {
				if att.Approved {
					approvals++
				} else {
					rejections++
				}
			}
		}
		processed++
		return false
	})
	scanned = processed
	thresholdMet = approvals >= threshold
	return approvals, rejections, threshold, thresholdMet, scanned, complete
}

func csvContains(csv, needle string) bool {
	start := 0
	for i := 0; i <= len(csv); i++ {
		if i == len(csv) || csv[i] == ',' {
			if csv[start:i] == needle {
				return true
			}
			start = i + 1
		}
	}
	return false
}

func validateArtifactHashMetadata(hash, algorithm, artifactType string) {
	if algorithm == "git-sha1" && len(hash) != 40 {
		panic("git-sha1 artifact hash must be 40 hexadecimal characters")
	}
	if (algorithm == "sha256" || algorithm == "git-sha256") && len(hash) != 64 {
		panic("sha256 artifact hash must be 64 hexadecimal characters")
	}
	if artifactType == "git-object" && algorithm != "git-sha1" && algorithm != "git-sha256" {
		panic("git-object artifacts must use a git object hash algorithm")
	}
}

func validateEvidenceMirrors(input string) {
	validateLength(input, maxURILength*3, "evidence mirror URIs")
	if input == "" {
		return
	}
	start := 0
	for i := 0; i <= len(input); i++ {
		if i == len(input) || input[i] == '|' {
			validateURI(input[start:i], true)
			start = i + 1
		}
	}
}

func validateSHA256(hash string) {
	if len(hash) != 64 {
		panic("evidence hash must be a 64-character SHA-256 hex digest")
	}
	validateHash(hash)
}

func validateOptionalSHA256(hash string) {
	if hash != "" {
		validateSHA256(hash)
	}
}

func validateVerifierCSV(csv string) {
	start := 0
	for i := 0; i <= len(csv); i++ {
		if i == len(csv) || csv[i] == ',' {
			verifier := csv[start:i]
			if verifier == "" {
				panic("verifier list contains an empty entry")
			}
			if strings.TrimSpace(verifier) != verifier {
				panic("verifier list entries must not contain whitespace")
			}
			if csvContains(csv[:start], verifier) {
				panic("verifier list contains a duplicate entry")
			}
			start = i + 1
		}
	}
}

func verifierCSVCount(csv string) int {
	if csv == "" {
		return 0
	}
	count := 1
	for _, c := range csv {
		if c == ',' {
			count++
		}
	}
	return count
}

func validatePagination(offset, limit int) {
	if offset < 0 {
		panic("offset must not be negative")
	}
	if limit <= 0 {
		panic("limit must be positive")
	}
	if limit > maxQueryLimit {
		panic("limit is too large")
	}
}

func inferArtifactType(hash string) (string, string) {
	if len(hash) == 40 {
		return "git-sha1", "git-object"
	}
	return "sha256", "file"
}

func validateArtifactMetadata(algorithm, artifactType string) {
	if algorithm != "git-sha1" && algorithm != "sha256" && algorithm != "git-sha256" {
		panic("unsupported artifact hash algorithm")
	}
	if artifactType != "git-object" && artifactType != "file" && artifactType != "uri" {
		panic("unsupported artifact type")
	}
}

func attestationBaseKey(recordID uint64, verifier address) string {
	return recordKey(recordID) + ":" + verifier.String()
}

func GetAttestation(recordID uint64, verifier address) (Attestation, bool) {
	value := attestations.Get(attestationKey(recordID, verifier))
	if value == nil {
		return Attestation{}, false
	}
	att := value.(*Attestation)
	return *att, true
}

func Stats() (recordCount, attestationCount int) {
	return records.Size(), attestations.Size()
}

func mustRecord(recordID uint64) *WorkRecord {
	value := records.Get(recordKey(recordID))
	if value == nil {
		panic("work record not found")
	}
	return value.(*WorkRecord)
}

func recordKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) > 20 {
		panic("record id overflow")
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func attestationKey(recordID uint64, verifier address) string {
	return attestationBaseKey(recordID, verifier)
}

func artifactClaimKey(artifactHash string, creator address) string {
	return artifactClaimPrefix(artifactHash) + creator.String()
}

func artifactClaimPrefix(artifactHash string) string {
	return artifactHash + ":"
}

func jsonEscape(input string) string {
	out := ""
	for _, c := range input {
		switch c {
		case '"':
			out += "\\\""
		case '\\':
			out += "\\\\"
		case '\n':
			out += "\\n"
		case '\r':
			out += "\\r"
		case '\t':
			out += "\\t"
		default:
			if c < ' ' || c == 0x7f {
				out += "\\u00" + hexByte(byte(c))
			} else {
				out += string(c)
			}
		}
	}
	return out
}

func hexByte(b byte) string {
	hex := "0123456789abcdef"
	return string(hex[b>>4]) + string(hex[b&0x0f])
}

func validateHash(hash string) {
	if len(hash) != 40 && len(hash) != 64 {
		panic("hash must be a 40-character git object id or 64-character SHA-256 hex digest")
	}
	for _, c := range hash {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("hash must be lowercase hexadecimal")
		}
	}
}

func validateOptionalHash(hash string) {
	if hash != "" {
		validateHash(hash)
	}
}

func validateEvidencePair(uri, hash string) {
	if (uri == "") != (hash == "") {
		panic("evidence URI and hash must be provided together")
	}
}

func validateURI(uri string, required bool) {
	if uri == "" {
		if required {
			panic("URI is required")
		}
		return
	}
	validateLength(uri, maxURILength, "URI")
	if strings.TrimSpace(uri) != uri {
		panic("URI must not have leading or trailing whitespace")
	}
	for _, c := range uri {
		if c <= ' ' || c == 0x7f {
			panic("URI must not contain control characters or whitespace")
		}
	}
}

func validateLength(s string, max int, field string) {
	if len(s) > max {
		panic(field + " is too long")
	}
}
