
package evidence

import (
	"encoding/hex"
	"sort"
)

const (
	MaxEvidenceIDLength = 128
	MaxPageSize         = 100
)

type EvidenceRecord struct {
	EvidenceID   string
	Fingerprint  string
	RegisteredBy address
}

var records = map[string]EvidenceRecord{}

// Register stores a SHA-256 evidence fingerprint.
// Only direct user transactions are accepted.
func Register(cur realm, evidenceID string, fingerprint string) {
	if !cur.Previous().IsUserCall() {
		panic("user transaction required")
	}

	if evidenceID == "" {
		panic("evidence ID cannot be empty")
	}

	if len(evidenceID) > MaxEvidenceIDLength {
		panic("evidence ID cannot exceed 128 characters")
	}

	if len(fingerprint) != 64 {
		panic("fingerprint must be a 64-character SHA-256 hash")
	}

	decoded, err := hex.DecodeString(fingerprint)
	if err != nil || len(decoded) != 32 {
		panic("fingerprint must contain valid hexadecimal characters")
	}

	if records[evidenceID].EvidenceID != "" {
		panic("evidence ID already registered")
	}

	records[evidenceID] = EvidenceRecord{
		EvidenceID:   evidenceID,
		Fingerprint:  hex.EncodeToString(decoded),
		RegisteredBy: cur.Previous().Address(),
	}
}

// Get returns an evidence record.
// An empty record is returned when the ID does not exist.
func Get(evidenceID string) EvidenceRecord {
	return records[evidenceID]
}

// Exists reports whether an evidence ID is registered.
func Exists(evidenceID string) bool {
	return records[evidenceID].EvidenceID != ""
}

// Count returns the total number of registered records.
func Count() int {
	return len(records)
}

// Render provides a simple realm description.
func Render(path string) string {
	if path == "" {
		return "TAS Evidence Registry"
	}

	return "TAS Evidence Registry: " + path
}

// List returns all records in deterministic ID order.
func List() []EvidenceRecord {
	ids := make([]string, 0, len(records))

	for id := range records {
		ids = append(ids, id)
	}

	sort.Strings(ids)

	result := make([]EvidenceRecord, 0, len(ids))

	for _, id := range ids {
		result = append(result, records[id])
	}

	return result
}

// ListPage returns a bounded page of sorted records.
func ListPage(offset int, limit int) []EvidenceRecord {
	if offset < 0 || limit <= 0 || limit > MaxPageSize {
		return []EvidenceRecord{}
	}

	all := List()

	if offset >= len(all) {
		return []EvidenceRecord{}
	}

	remaining := len(all) - offset
	end := len(all)

	if limit < remaining {
		end = offset + limit
	}

	result := make([]EvidenceRecord, 0, end-offset)

	for i := offset; i < end; i++ {
		result = append(result, all[i])
	}

	return result
}

// IsRegisteredBy checks the address recorded at registration.
func IsRegisteredBy(evidenceID string, caller address) bool {
	record := records[evidenceID]

	if record.EvidenceID == "" {
		return false
	}

	return record.RegisteredBy == caller
}

// VerifyFingerprint verifies a SHA-256 fingerprint.
// Hexadecimal comparison is case-insensitive.
func VerifyFingerprint(evidenceID string, fingerprint string) bool {
	record := records[evidenceID]

	if record.EvidenceID == "" || len(fingerprint) != 64 {
		return false
	}

	decoded, err := hex.DecodeString(fingerprint)
	if err != nil || len(decoded) != 32 {
		return false
	}

	return record.Fingerprint == hex.EncodeToString(decoded)
}

type RegistryStats struct {
	TotalRecords int
	Active       bool
}

// RegistrySummary returns basic registry statistics.
func RegistrySummary() RegistryStats {
	return RegistryStats{
		TotalRecords: Count(),
		Active:       true,
	}
}
