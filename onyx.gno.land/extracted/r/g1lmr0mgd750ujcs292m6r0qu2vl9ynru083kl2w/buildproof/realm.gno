package buildproof

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// WorkVersion is an append-only commitment submitted by a creator.
type WorkVersion struct {
	ID            int
	Version       int
	Creator       string
	Title         string
	ReferenceURL  string
	SHA256        string
	CreatedHeight int64
}

var workVersions []WorkVersion
var nextWorkID int

// validDigest accepts exactly 64 hexadecimal characters (a SHA-256 digest).
func validDigest(digest string) bool {
	if len(digest) != 64 {
		return false
	}
	for i := 0; i < len(digest); i++ {
		c := digest[i]
		if !((c >= '0' && c <= '9') ||
			(c >= 'a' && c <= 'f') ||
			(c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func validateMetadata(title, referenceURL, digest string) {
	if len(strings.TrimSpace(title)) == 0 || len(title) > 120 {
		panic("title must contain 1-120 characters")
	}
	if len(referenceURL) == 0 || len(referenceURL) > 240 {
		panic("reference URL must contain 1-240 characters")
	}
	if !strings.HasPrefix(referenceURL, "https://") {
		panic("reference URL must use https://")
	}
	if !validDigest(digest) {
		panic("SHA-256 digest must be 64 hexadecimal characters")
	}
}

// AddWork registers the first commitment for a work.
// The creator is derived from the original transaction signer.
func AddWork(_ realm, title, referenceURL, digest string) int {
	validateMetadata(title, referenceURL, digest)

	nextWorkID++
	id := nextWorkID
	record := WorkVersion{
		ID:            id,
		Version:       1,
		Creator:       unsafe.OriginCaller().String(),
		Title:         strings.TrimSpace(title),
		ReferenceURL:  referenceURL,
		SHA256:        strings.ToLower(digest),
		CreatedHeight: runtime.ChainHeight(),
	}
	workVersions = append(workVersions, record)
	chain.Emit("BuildProofWorkRegistered", "work_id", strconv.Itoa(id), "creator", record.Creator, "digest", record.SHA256)
	return id
}

// AddVersion appends a new commitment. Only the original creator may update it.
// Earlier versions are never modified or removed.
func AddVersion(_ realm, workID int, referenceURL, digest string) int {
	validateMetadata("version", referenceURL, digest)

	if workID < 1 || workID > len(workVersions) {
		panic("work not found")
	}

	var original WorkVersion
	found := false
	for i := 0; i < len(workVersions); i++ {
		if workVersions[i].ID == workID && workVersions[i].Version == 1 {
			original = workVersions[i]
			found = true
			break
		}
	}
	if !found {
		panic("work not found")
	}
	caller := unsafe.OriginCaller().String()
	if caller != original.Creator {
		panic("only the original creator may add a version")
	}

	version := 1
	for i := 0; i < len(workVersions); i++ {
		if workVersions[i].ID == workID && workVersions[i].Version >= version {
			version = workVersions[i].Version + 1
		}
	}

	record := WorkVersion{
		ID:            workID,
		Version:       version,
		Creator:       original.Creator,
		Title:         original.Title,
		ReferenceURL:  referenceURL,
		SHA256:        strings.ToLower(digest),
		CreatedHeight: runtime.ChainHeight(),
	}
	workVersions = append(workVersions, record)
	chain.Emit("BuildProofVersionAdded", "work_id", strconv.Itoa(workID), "version", strconv.Itoa(version), "creator", record.Creator, "digest", record.SHA256)
	return version
}

// GetRecord returns a copy of the requested append-only record.
func GetRecord(index int) WorkVersion {
	if index < 1 || index > len(workVersions) {
		panic("record not found")
	}
	return workVersions[index-1]
}

// RecordCount returns the number of committed versions across all works.
func RecordCount() int {
	return len(workVersions)
}

// Render provides a public, read-only summary for gnoweb.
func Render(path string) string {
	out := "# BuildProof Registry\n\n"
	out += "Public append-only commitments: **" + strconv.Itoa(len(workVersions)) + "**\n\n"
	out += "Each record contains a signer address, title, HTTPS reference, SHA-256 digest, version, and block height.\n\n"
	out += "| Record | Work ID | Version | Creator | SHA-256 | Height |\n"
	out += "|---:|---:|---:|---|---|---:|\n"
	for i, record := range workVersions {
		out += "| " + strconv.Itoa(i+1) + " | " + strconv.Itoa(record.ID)
		out += " | " + strconv.Itoa(record.Version) + " | " + record.Creator
		out += " | " + record.SHA256 + " | " + strconv.FormatInt(record.CreatedHeight, 10) + " |\n"
	}
	out += "\n[Source code](https://github.com/chiboyPascalm/buildproof) · BuildProof is an evidence tool, not a legal ownership determination."
	return out
}
