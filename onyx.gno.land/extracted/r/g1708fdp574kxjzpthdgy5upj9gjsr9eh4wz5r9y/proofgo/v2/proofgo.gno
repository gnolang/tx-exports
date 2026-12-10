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
	ID             uint64
	Creator        address
	CreatorPkgPath string
	ArtifactURI    string
	ArtifactHash   string
	EvidenceURI    string
	EvidenceHash   string
	Summary        string
	CreatedAt      int64
	CreatedHeight  int64
	Revoked        bool
	RevokedReason  string
	ApprovalCount  int
	RejectionCount int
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
	nextRecordID   uint64
	records        = avl.NewTree() // zero-padded record id -> *WorkRecord
	artifactClaims = avl.NewTree() // artifact hash + ":" + creator -> uint64 record id
	attestations   = avl.NewTree() // zero-padded record id + ":" + verifier -> *Attestation
)

func RegisterWork(cur realm, artifactURI, artifactHash, evidenceURI, evidenceHash, summary string) uint64 {
	validateURI(artifactURI, true)
	validateHash(artifactHash)
	validateURI(evidenceURI, false)
	validateOptionalHash(evidenceHash)
	validateEvidencePair(evidenceURI, evidenceHash)
	validateLength(summary, maxSummaryLength, "summary")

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
		ID:             id,
		Creator:        creator,
		CreatorPkgPath: creatorPkgPath,
		ArtifactURI:    artifactURI,
		ArtifactHash:   artifactHash,
		EvidenceURI:    evidenceURI,
		EvidenceHash:   evidenceHash,
		Summary:        summary,
		CreatedAt:      now.Unix(),
		CreatedHeight:  height,
	}

	key := recordKey(id)
	records.Set(key, rec)
	artifactClaims.Set(claimKey, id)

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
	validateHash(evidenceHash)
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

		chain.Emit(
			EventAttestationUpdated,
			"record_id", strconv.FormatUint(recordID, 10),
			"verifier", verifier.String(),
			"approved", strconv.FormatBool(approved),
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

func GetWorkByHash(artifactHash string) (WorkRecord, bool) {
	claims := GetClaimsByHash(artifactHash)
	if len(claims) == 0 {
		return WorkRecord{}, false
	}
	return GetWork(claims[0])
}

func GetClaimsByHash(artifactHash string) []uint64 {
	claims := []uint64{}
	prefix := artifactClaimPrefix(artifactHash)
	artifactClaims.Iterate(prefix, artifactHash+";", func(_ string, value any) bool {
		claims = append(claims, value.(uint64))
		return false
	})
	return claims
}

func ArtifactClaimCount(artifactHash string) int {
	count := 0
	artifactClaims.Iterate(artifactClaimPrefix(artifactHash), artifactHash+";", func(_ string, _ any) bool {
		count++
		return false
	})
	return count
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
	return recordKey(recordID) + ":" + verifier.String()
}

func artifactClaimKey(artifactHash string, creator address) string {
	return artifactClaimPrefix(artifactHash) + creator.String()
}

func artifactClaimPrefix(artifactHash string) string {
	return artifactHash + ":"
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
