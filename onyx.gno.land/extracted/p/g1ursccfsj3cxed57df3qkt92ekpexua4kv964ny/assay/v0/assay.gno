// Package assay is the data model for Assay: signed claims ("attestations")
// made by an issuer about a subject address.
//
// This package holds no state. The registry realm at r/<ns>/assay/v0 stores
// the claims; any app can import that realm and check claims with one line.
package assay

import "errors"

const (
	MaxSchemaLen = 64   // max length of a schema name
	MaxDescLen   = 200  // max length of a schema description
	MaxDataLen   = 256  // max bytes of free-form data on one attestation
	MaxTrusted   = 10   // max trusted issuers accepted by one check
	MaxPage      = 50   // max results returned by one paginated read
	MaxOffset    = 1000 // max offset accepted by paginated reads
)

// Schema describes a kind of claim, for example "namespace-owner".
type Schema struct {
	Name        string
	Description string
	Creator     address
}

// Attestation is one claim: Issuer says something (Schema, Data) about Subject.
// Expiry is a unix timestamp in seconds; 0 means it never expires.
type Attestation struct {
	Issuer   address
	Subject  address
	Schema   string
	Data     string
	IssuedAt int64
	Expiry   int64
	Revoked  bool
}

// IsValid reports whether the attestation is usable at time now (unix seconds):
// it must not be revoked and must not have expired.
func (a Attestation) IsValid(now int64) bool {
	if a.Revoked {
		return false
	}
	return a.Expiry == 0 || now < a.Expiry
}

// Key is the storage key for the latest attestation by issuer about subject
// under schema. Addresses have a fixed length and schema names cannot contain
// '|', so keys are unambiguous.
func Key(subject address, schema string, issuer address) string {
	return subject.String() + "|" + schema + "|" + issuer.String()
}

// SubjectPrefix returns the [start, end) key range covering every attestation
// about subject. '}' is the byte right after '|'.
func SubjectPrefix(subject address) (start, end string) {
	s := subject.String()
	return s + "|", s + "}"
}

// ValidateSchema checks a schema name: 1 to MaxSchemaLen characters from
// a-z, 0-9, '-', '_' and '.'.
func ValidateSchema(name string) error {
	if len(name) == 0 || len(name) > MaxSchemaLen {
		return errors.New("schema name must be 1 to 64 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
			c == '-' || c == '_' || c == '.'
		if !ok {
			return errors.New("schema name may only use a-z, 0-9, '-', '_' and '.'")
		}
	}
	return nil
}

// ValidateData checks the free-form data size.
func ValidateData(data string) error {
	if len(data) > MaxDataLen {
		return errors.New("data too long (max 256 bytes)")
	}
	return nil
}
