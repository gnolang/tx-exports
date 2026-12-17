package proofpass

// Status is the lifecycle state of an attestation.
//
//	Pending --accept--> Active --revoke--> Revoked
//	Pending --decline-> Declined
//	Pending --cancel--> Cancelled
type Status uint8

const (
	StatusPending Status = iota + 1
	StatusActive
	StatusDeclined
	StatusCancelled
	StatusRevoked
)

func (s Status) String() string {
	switch s {
	case StatusPending:
		return "Pending"
	case StatusActive:
		return "Active"
	case StatusDeclined:
		return "Declined"
	case StatusCancelled:
		return "Cancelled"
	case StatusRevoked:
		return "Revoked"
	}
	return "Unknown"
}

// Verification reasons returned by CheckCredential / GetAttestation.
const (
	ReasonValid           = "valid"
	ReasonNoRecord        = "no_record"
	ReasonPending         = "pending"
	ReasonDeclined        = "declined"
	ReasonCancelled       = "cancelled"
	ReasonRevoked         = "revoked"
	ReasonExpired         = "expired"
	ReasonIssuerSuspended = "issuer_suspended"
	ReasonIssuerUnknown   = "issuer_unknown"
)

// Profile is a holder's public passport. Only public, non-sensitive fields.
type Profile struct {
	Owner       address
	DisplayName string
	Bio         string
	CreatedAt   int64 // unix seconds (block time)
	UpdatedAt   int64
}

// Issuer is an organization admitted by the registry admin.
type Issuer struct {
	Address      address
	Name         string
	Website      string // optional, validated https URL
	Active       bool
	RegisteredAt int64
	UpdatedAt    int64
	Issued       int // number of offers ever created
}

// Attestation is a non-transferable credential record. Records are never
// deleted: terminal states keep the full history.
type Attestation struct {
	ID           uint64
	Subject      address
	Issuer       address
	Kind         string
	Title        string
	Description  string
	EvidenceHash string // optional lowercase hex SHA-256 of public evidence
	OfferedAt    int64
	AcceptedAt   int64 // 0 unless accepted
	ExpiresAt    int64 // 0 = no expiry
	Status       Status
	RevokedAt    int64 // 0 unless revoked
	ClosedAt     int64 // decline / cancel time, 0 otherwise
}

// Validity is the computed verification outcome of a record at read time.
type Validity struct {
	Valid  bool
	Reason string
}

// IsExpired reports whether the record has an expiry that is at or before now.
func (a Attestation) IsExpired(now int64) bool {
	return a.ExpiresAt != 0 && a.ExpiresAt <= now
}

// isLive reports whether the record blocks a new offer for the same
// subject/issuer/kind: a pending offer or an active credential that has not expired.
func (a *Attestation) isLive(now int64) bool {
	if a.Status != StatusPending && a.Status != StatusActive {
		return false
	}
	return !a.IsExpired(now)
}
