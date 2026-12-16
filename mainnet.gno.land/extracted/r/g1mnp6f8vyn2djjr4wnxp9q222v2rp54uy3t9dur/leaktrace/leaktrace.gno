// Package leaktrace is a Gno.land realm that lets a data owner prove which
// partner leaked a shared dataset.
//
// How it works:
//  1. The owner registers a dataset by the hash of its master file.
//  2. For every partner, the owner issues a license. Each partner's copy of
//     the data carries a few realistic fake records (canaries). The realm only
//     stores a commitment: sha256(salt + ":" + canary digests). The canaries
//     themselves stay secret, so a leaker cannot find and strip them.
//  3. The partner signs a receipt on-chain for the exact copy they received.
//  4. When a leaked file turns up, the owner files a leak report and reveals
//     the salt and canary digests. The realm recomputes the commitment and
//     marks the report as verified only if it matches the license. Reports
//     can never be edited or deleted.
//  5. The accused partner can post one public response to each report.
package leaktrace

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"chain/runtime"
)

// License status values.
const (
	LicenseActive  = "active"
	LicenseRevoked = "revoked"
)

// Limits keep storage (and the deposit it locks) small.
const (
	maxNameLen     = 80
	maxLabelLen    = 80
	maxSourceLen   = 280
	maxNoteLen     = 500
	maxResponseLen = 500
	maxDigests     = 64
)

// Dataset is a file an owner shares with partners.
type Dataset struct {
	ID       int
	Owner    address
	Name     string
	DataHash string // sha256 hex of the clean master file
	Rows     int
	Height   int64
	Licenses []int
	Reports  []int
}

// License ties one partner address to one fingerprinted copy of a dataset.
type License struct {
	ID           int
	DatasetID    int
	Partner      address
	Label        string // partner name, for example "Courier Co"
	Commitment   string // sha256 hex of salt + ":" + canary digests
	Status       string
	IssuedHeight int64
	CopyHash     string // sha256 hex of the copy the partner acknowledged
	AckHeight    int64  // 0 until the partner acknowledges
	AckCount     int
}

// LeakReport is a permanent record that a leaked file was traced to a license.
type LeakReport struct {
	ID           int
	DatasetID    int
	LicenseID    int
	Reporter     address
	EvidenceHash string // sha256 hex of the leaked file as found
	Source       string // where it was found, for example a URL
	Matched      int    // canaries found in the leaked file
	Total        int    // canaries revealed for this license
	Confidence   int    // 0 to 100, from the matcher
	Verified     bool   // revealed canaries match the license commitment
	Note         string
	Height       int64
	Response     string // the partner's one public response
	RespHeight   int64
}

var (
	datasets []*Dataset
	licenses []*License
	reports  []*LeakReport
)

// ComputeCommitment returns sha256 hex of salt + ":" + digests. The owner's
// tooling uses the same function off-chain (or calls it with qeval) before
// issuing a license, so both sides always agree on the format.
// digests is a comma separated list of lowercase sha256 hex strings, one per
// canary record, in a fixed order.
func ComputeCommitment(salt string, digests string) string {
	sum := sha256.Sum256([]byte(salt + ":" + normalizeDigests(digests)))
	return hex.EncodeToString(sum[:])
}

// RegisterDataset records a new dataset owned by the caller and returns its ID.
func RegisterDataset(cur realm, name string, dataHash string, rows int) int {
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	if name == "" || len(name) > maxNameLen {
		panic("name must be 1 to 80 characters")
	}
	if !isHex64(dataHash) {
		panic("dataHash must be a sha256 hex string")
	}
	if rows < 0 {
		panic("rows must not be negative")
	}
	ds := &Dataset{
		ID:       len(datasets),
		Owner:    caller,
		Name:     name,
		DataHash: strings.ToLower(dataHash),
		Rows:     rows,
		Height:   runtime.ChainHeight(),
	}
	datasets = append(datasets, ds)
	return ds.ID
}

// IssueLicense gives a partner address a license to one fingerprinted copy.
// Only the dataset owner can call it. partner is a bech32 address (g1...).
func IssueLicense(cur realm, datasetID int, partner string, label string, commitment string) int {
	caller := cur.Previous().Address()
	ds := mustDataset(datasetID)
	if ds.Owner != caller {
		panic("only the dataset owner can issue licenses")
	}
	p := address(strings.TrimSpace(partner))
	if !p.IsValid() {
		panic("partner is not a valid address")
	}
	if p == caller {
		panic("owner cannot license to themselves")
	}
	label = strings.TrimSpace(label)
	if label == "" || len(label) > maxLabelLen {
		panic("label must be 1 to 80 characters")
	}
	if !isHex64(commitment) {
		panic("commitment must be a sha256 hex string")
	}
	commitment = strings.ToLower(commitment)
	for _, lid := range ds.Licenses {
		if licenses[lid].Commitment == commitment {
			panic("commitment already used for this dataset")
		}
	}
	lic := &License{
		ID:           len(licenses),
		DatasetID:    ds.ID,
		Partner:      p,
		Label:        label,
		Commitment:   commitment,
		Status:       LicenseActive,
		IssuedHeight: runtime.ChainHeight(),
	}
	licenses = append(licenses, lic)
	ds.Licenses = append(ds.Licenses, lic.ID)
	return lic.ID
}

// AcknowledgeCopy is the partner's signed receipt for the copy they received.
// Calling it again with a new copy hash records a fresh download.
func AcknowledgeCopy(cur realm, licenseID int, copyHash string) {
	caller := cur.Previous().Address()
	lic := mustLicense(licenseID)
	if lic.Partner != caller {
		panic("only the licensed partner can acknowledge this copy")
	}
	if lic.Status != LicenseActive {
		panic("license is revoked")
	}
	if !isHex64(copyHash) {
		panic("copyHash must be a sha256 hex string")
	}
	lic.CopyHash = strings.ToLower(copyHash)
	lic.AckHeight = runtime.ChainHeight()
	lic.AckCount++
}

// RevokeLicense ends a partner's license. History stays on-chain.
func RevokeLicense(cur realm, licenseID int) {
	caller := cur.Previous().Address()
	lic := mustLicense(licenseID)
	if datasets[lic.DatasetID].Owner != caller {
		panic("only the dataset owner can revoke licenses")
	}
	if lic.Status == LicenseRevoked {
		panic("license already revoked")
	}
	lic.Status = LicenseRevoked
}

// FileLeakReport traces a leaked file to a license. The owner reveals the
// salt and canary digests for that license; the realm checks them against
// the stored commitment. matched is how many of those canaries the matcher
// found in the leaked file. Reports are permanent.
func FileLeakReport(cur realm, licenseID int, salt string, digests string, matched int, confidence int, evidenceHash string, source string, note string) int {
	caller := cur.Previous().Address()
	lic := mustLicense(licenseID)
	ds := datasets[lic.DatasetID]
	if ds.Owner != caller {
		panic("only the dataset owner can file a leak report")
	}
	norm := normalizeDigests(digests)
	if norm == "" {
		panic("digests must not be empty")
	}
	parts := strings.Split(norm, ",")
	if len(parts) > maxDigests {
		panic("too many digests")
	}
	for _, d := range parts {
		if !isHex64(d) {
			panic("each digest must be a sha256 hex string")
		}
	}
	if matched < 1 || matched > len(parts) {
		panic("matched must be between 1 and the number of digests")
	}
	if confidence < 0 || confidence > 100 {
		panic("confidence must be 0 to 100")
	}
	if !isHex64(evidenceHash) {
		panic("evidenceHash must be a sha256 hex string")
	}
	source = strings.TrimSpace(source)
	if len(source) > maxSourceLen {
		panic("source is too long")
	}
	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic("note is too long")
	}
	verified := ComputeCommitment(salt, norm) == lic.Commitment
	if !verified {
		panic("revealed canaries do not match this license")
	}
	r := &LeakReport{
		ID:           len(reports),
		DatasetID:    ds.ID,
		LicenseID:    lic.ID,
		Reporter:     caller,
		EvidenceHash: strings.ToLower(evidenceHash),
		Source:       source,
		Matched:      matched,
		Total:        len(parts),
		Confidence:   confidence,
		Verified:     verified,
		Note:         note,
		Height:       runtime.ChainHeight(),
	}
	reports = append(reports, r)
	ds.Reports = append(ds.Reports, r.ID)
	return r.ID
}

// RespondToReport lets the accused partner post one public response.
func RespondToReport(cur realm, reportID int, response string) {
	caller := cur.Previous().Address()
	r := mustReport(reportID)
	if licenses[r.LicenseID].Partner != caller {
		panic("only the accused partner can respond")
	}
	if r.Response != "" {
		panic("a response was already posted")
	}
	response = strings.TrimSpace(response)
	if response == "" || len(response) > maxResponseLen {
		panic("response must be 1 to 500 characters")
	}
	r.Response = response
	r.RespHeight = runtime.ChainHeight()
}

// Read helpers, handy with gnokey query vm/qeval and for the web app.

func DatasetCount() int { return len(datasets) }
func LicenseCount() int { return len(licenses) }
func ReportCount() int  { return len(reports) }

// GetDataset returns one dataset as a single line of text.
func GetDataset(id int) string {
	ds := mustDataset(id)
	return "dataset " + strconv.Itoa(ds.ID) + " | " + ds.Name + " | owner " + ds.Owner.String() +
		" | hash " + ds.DataHash + " | rows " + strconv.Itoa(ds.Rows) +
		" | licenses " + strconv.Itoa(len(ds.Licenses)) + " | reports " + strconv.Itoa(len(ds.Reports))
}

// GetLicense returns one license as a single line of text.
func GetLicense(id int) string {
	l := mustLicense(id)
	return "license " + strconv.Itoa(l.ID) + " | dataset " + strconv.Itoa(l.DatasetID) + " | " + l.Label +
		" | partner " + l.Partner.String() + " | " + l.Status + " | acks " + strconv.Itoa(l.AckCount)
}

// GetReport returns one leak report as a single line of text.
func GetReport(id int) string {
	r := mustReport(id)
	return "report " + strconv.Itoa(r.ID) + " | dataset " + strconv.Itoa(r.DatasetID) + " | license " + strconv.Itoa(r.LicenseID) +
		" | matched " + strconv.Itoa(r.Matched) + "/" + strconv.Itoa(r.Total) +
		" | confidence " + strconv.Itoa(r.Confidence) + " | verified " + strconv.FormatBool(r.Verified)
}

// LicensesOf lists license IDs held by a partner, comma separated.
func LicensesOf(partner string) string {
	p := address(partner)
	out := []string{}
	for _, l := range licenses {
		if l.Partner == p {
			out = append(out, strconv.Itoa(l.ID))
		}
	}
	return strings.Join(out, ",")
}

// internal helpers

func mustDataset(id int) *Dataset {
	if id < 0 || id >= len(datasets) {
		panic("dataset not found")
	}
	return datasets[id]
}

func mustLicense(id int) *License {
	if id < 0 || id >= len(licenses) {
		panic("license not found")
	}
	return licenses[id]
}

func mustReport(id int) *LeakReport {
	if id < 0 || id >= len(reports) {
		panic("report not found")
	}
	return reports[id]
}

func isHex64(s string) bool {
	s = strings.TrimSpace(s)
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		ok := (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
		if !ok {
			return false
		}
	}
	return true
}

// normalizeDigests lowercases, trims spaces and drops empty entries.
func normalizeDigests(digests string) string {
	out := []string{}
	for _, d := range strings.Split(digests, ",") {
		d = strings.ToLower(strings.TrimSpace(d))
		if d != "" {
			out = append(out, d)
		}
	}
	return strings.Join(out, ",")
}
