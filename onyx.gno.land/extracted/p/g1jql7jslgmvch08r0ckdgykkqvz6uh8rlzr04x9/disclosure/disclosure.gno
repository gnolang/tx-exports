// Package disclosure holds the pure, stateless logic of Disclosure
// Tavern: report types, severity/status enums, input validation, and the
// legal status-transition machine. It has no realm state and no coin
// logic, so every rule here is unit-testable without a chain.
package disclosure

import (
	"strings"
)

// Severity of a vulnerability report.
type Severity int

const (
	SeverityLow Severity = iota + 1
	SeverityMedium
	SeverityHigh
	SeverityCritical
)

func (s Severity) String() string {
	switch s {
	case SeverityLow:
		return "Low"
	case SeverityMedium:
		return "Medium"
	case SeverityHigh:
		return "High"
	case SeverityCritical:
		return "Critical"
	default:
		return "Unknown"
	}
}

// ParseSeverity parses a severity label. It accepts exactly the labels
// produced by Severity.String().
func ParseSeverity(s string) (Severity, bool) {
	switch s {
	case "Low":
		return SeverityLow, true
	case "Medium":
		return SeverityMedium, true
	case "High":
		return SeverityHigh, true
	case "Critical":
		return SeverityCritical, true
	default:
		return 0, false
	}
}

// Status of a report in the disclosure lifecycle.
type Status int

const (
	StatusReceived Status = iota + 1
	StatusTriaged
	StatusValidated
	StatusFixed
	StatusDisclosed
	StatusAwarded
	StatusWithdrawn
)

func (s Status) String() string {
	switch s {
	case StatusReceived:
		return "Received"
	case StatusTriaged:
		return "Triaged"
	case StatusValidated:
		return "Validated"
	case StatusFixed:
		return "Fixed"
	case StatusDisclosed:
		return "Disclosed"
	case StatusAwarded:
		return "Awarded"
	case StatusWithdrawn:
		return "Withdrawn"
	default:
		return "Unknown"
	}
}

// CanTransition reports whether moving a report from -> to is legal.
// The lifecycle is:
//
//	Received -> Triaged -> Validated -> Fixed -> Disclosed
//	Validated -> Awarded -> Fixed (the award is a side branch: an
//	awarded report can still be fixed and disclosed, it is never
//	stranded by the payout)
//	Received -> Withdrawn (reporter only, before triage)
func CanTransition(from, to Status) bool {
	switch from {
	case StatusReceived:
		return to == StatusTriaged || to == StatusWithdrawn
	case StatusTriaged:
		return to == StatusValidated
	case StatusValidated:
		return to == StatusFixed || to == StatusAwarded
	case StatusAwarded:
		return to == StatusFixed
	case StatusFixed:
		return to == StatusDisclosed
	default:
		return false
	}
}

// IsOpen reports whether a report still needs keeper attention.
func (s Status) IsOpen() bool {
	return s == StatusReceived || s == StatusTriaged ||
		s == StatusValidated || s == StatusAwarded || s == StatusFixed
}

// IsValidReportHash reports whether h is a 64-character hex string, i.e.
// a SHA-256 commitment of the full off-chain report. The report itself
// is never stored on-chain.
func IsValidReportHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

// ValidateTitle checks a report title: 1-120 chars, single line.
func ValidateTitle(title string) bool {
	if len(title) == 0 || len(title) > 120 {
		return false
	}
	return !strings.Contains(title, "\n")
}

// ValidateScope checks a scope string: 1-200 chars, single line.
func ValidateScope(scope string) bool {
	if len(scope) == 0 || len(scope) > 200 {
		return false
	}
	return !strings.Contains(scope, "\n")
}

// ValidateNote checks a history note: at most 500 chars.
func ValidateNote(note string) bool {
	return len(note) <= 500
}

// ValidateAward checks a bounty award: positive and within the pot.
func ValidateAward(amount, pot int64) bool {
	return amount > 0 && amount <= pot
}

// HistoryEvent is one entry in a report's audit trail.
type HistoryEvent struct {
	Status Status
	Note   string
	At     int64 // unix seconds (block time)
}

// Report is a single vulnerability disclosure commitment.
type Report struct {
	ID          int
	Title       string
	Scope       string
	Severity    Severity
	ReportHash  string // SHA-256 hex of the full off-chain report
	Reporter    address
	Status      Status
	SubmittedAt int64 // unix seconds (block time)
	TriagedAt   int64 // 0 until triaged
	Awarded     int64 // total ugnot awarded, 0 until awarded
	History     []HistoryEvent
}

// TriageDuration returns the seconds from submission to triage, or -1
// if the report has not been triaged yet. It keys off status (not the
// timestamp) so it stays correct even when block time is zero, e.g. in
// a mocked test machine.
func (r Report) TriageDuration() int64 {
	switch r.Status {
	case StatusTriaged, StatusValidated, StatusFixed, StatusDisclosed, StatusAwarded:
		return r.TriagedAt - r.SubmittedAt
	default:
		return -1
	}
}

// MedianInt64 returns the median of xs, or -1 for an empty slice.
func MedianInt64(xs []int64) int64 {
	if len(xs) == 0 {
		return -1
	}
	sorted := make([]int64, len(xs))
	copy(sorted, xs)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j] < sorted[j-1]; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	if len(sorted)%2 == 1 {
		return sorted[len(sorted)/2]
	}
	mid := len(sorted) / 2
	return (sorted[mid-1] + sorted[mid]) / 2
}
