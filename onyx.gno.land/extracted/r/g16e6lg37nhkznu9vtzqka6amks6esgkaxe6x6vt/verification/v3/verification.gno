package verification

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

type report struct {
	source    string
	verdict   string
	matched   int
	total     int
	publisher address
	values    string
}

var reportPublisher = unsafe.OriginCaller()
var submissionCount int
var submitted = make(map[string]bool)
var reports = make(map[string]report)
var reportDigests []string

func validateDigest(digest string) {
	if len(digest) != 64 {
		panic("evidence hash must contain 64 hexadecimal characters")
	}
	for _, ch := range digest {
		if !((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')) {
			panic("evidence hash must be lowercase hexadecimal")
		}
	}
}

func record(hash string) int {
	validateDigest(hash)
	if submitted[hash] {
		panic("evidence hash already registered")
	}
	submissionCount++
	submitted[hash] = true
	return submissionCount
}

// RegisterEvidence preserves the digest-only interface.
func RegisterEvidence(_ realm, hash string) int {
	return record(hash)
}

// RegisterReport stores the publisher's summary of a local Gno execution.
func RegisterReport(_ realm, hash, source, verdict string, matched, total int) {
	registerReport(hash, source, verdict, matched, total, "")
}

func RegisterDetailedReport(_ realm, hash, source, verdict string, matched, total int, values string) {
	if len(values) == 0 || len(values) > 8192 || strings.Contains(values, "\x00") {
		panic("invalid result values")
	}
	registerReport(hash, source, verdict, matched, total, values)
}

func registerReport(hash, source, verdict string, matched, total int, values string) {
	if unsafe.OriginCaller() != reportPublisher {
		panic("execution reports require the registry publisher")
	}
	validateDigest(source)
	if matched < 0 || total < matched || total > 100000 {
		panic("invalid assertion counts")
	}
	expected := "failed"
	if total == 0 {
		expected = "inconclusive"
	} else if matched == total {
		expected = "passed"
	}
	if verdict != expected {
		panic("verdict does not match assertion counts")
	}
	// A digest-only registration cannot prevent a later report publication.
	if entry, exists := reports[hash]; exists {
		if values == "" || entry.values != "" || entry.source != source ||
			entry.verdict != verdict || entry.matched != matched || entry.total != total {
			panic("execution report already registered")
		}
		entry.values = values
		reports[hash] = entry
		return
	}
	if !submitted[hash] {
		record(hash)
	}
	reports[hash] = report{source, verdict, matched, total, reportPublisher, values}
	reportDigests = append(reportDigests, hash)
}

func Count() int {
	return submissionCount
}

func HasEvidence(hash string) bool {
	return submitted[hash]
}

func Render(path string) string {
	heading := "# RealmProof Evidence Registry\n\n"
	if path != "" {
		if !HasEvidence(path) {
			return heading + "Evidence digest not found.\n"
		}
		digest := "Registered evidence digest: `" + path + "`\n"
		entry, exists := reports[path]
		if !exists {
			return heading + digest
		}
		output := heading + "## Execution report\n\n" +
			"- Verdict: **" + entry.verdict + "**\n" +
			"- Assertions matched: " + strconv.Itoa(entry.matched) + " of " + strconv.Itoa(entry.total) + "\n" +
			"- Execution: local Gno\n" +
			"- Source SHA-256: `" + entry.source + "`\n" +
			"- Publisher: `" + string(entry.publisher) + "`\n\n" +
			digest + "\n"
		if entry.values != "" {
			// Indent every line so publisher data renders as literal Markdown code.
			normalized := strings.ReplaceAll(strings.ReplaceAll(entry.values, "\r\n", "\n"), "\r", "\n")
			output += "### Expected and observed values\n\n    " + strings.ReplaceAll(normalized, "\n", "\n    ") + "\n\n"
		}
		return output + "Compute SHA-256 over the original JSON report and compare it with the registered digest. " +
			"The summary is the publisher's account of the off-chain execution.\n"
	}
	output := heading + "Registered evidence hashes: " + strconv.Itoa(submissionCount) + "\n\n"
	if len(reportDigests) > 0 {
		output += "## Recent execution reports\n\n"
		base := strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
		for i := len(reportDigests) - 1; i >= 0 && i >= len(reportDigests)-10; i-- {
			hash := reportDigests[i]
			output += "- [" + hash[:12] + "…](" + base + ":" + hash + ") · " + reports[hash].verdict + "\n"
		}
		output += "\n"
	}
	return output + "This registry records commitments to evidence from publishers."
}
