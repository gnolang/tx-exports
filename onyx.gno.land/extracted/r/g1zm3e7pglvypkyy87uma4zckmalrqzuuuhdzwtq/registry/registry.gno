// RealmQuality is an on-chain registry of quality assessments for gno.land
// realms. Reviewers submit a structured score for a subject realm; the
// contract stores a content fingerprint, prevents duplicate submissions by the
// same reviewer, and exposes an aggregate leaderboard via Render.
//
// Scoring math lives in gno.land/p/g1zm3e7pglvypkyy87uma4zckmalrqzuuuhdzwtq/score so it can be tested and
// reused independently of this realm.
package registry

import (
	"gno.land/p/g1zm3e7pglvypkyy87uma4zckmalrqzuuuhdzwtq/score"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Assessment is one reviewer's signed-off evaluation of a subject realm.
type Assessment struct {
	Subject     string
	Reviewer    string
	Tests       int
	Docs        int
	Repro       int
	Deployment  int
	Note        string
	Total       int
	Fingerprint string
}

// aggregate holds running totals so the average is O(1) to read.
type aggregate struct {
	Sum   int
	Count int
	Last  int
}

var (
	assessments []Assessment
	// seen key = reviewer + "\x00" + subject, prevents one reviewer from
	// submitting twice for the same subject (sybil-ish double voting).
	seen map[string]bool
	// bySubject stores running aggregates keyed by subject path.
	bySubject map[string]*aggregate
)

func init() {
	seen = make(map[string]bool)
	bySubject = make(map[string]*aggregate)
}

func seenKey(reviewer, subject string) string {
	return reviewer + "\x00" + subject
}

// Submit records the caller's assessment of a subject realm.
// The reviewer identity is taken from the transaction caller, not from an
// argument, so one account cannot impersonate another.
func Submit(cur realm, subject string, tests, docs, repro, deployment int, note string) string {
	caller := unsafe.OriginCaller().String()
	if subject == "" {
		return "error: empty subject"
	}
	key := seenKey(caller, subject)
	if seen[key] {
		return "error: reviewer already assessed this subject"
	}

	r := score.Report{
		Subject:    subject,
		Reviewer:   caller,
		Tests:      tests,
		Docs:       docs,
		Repro:      repro,
		Deployment: deployment,
		Note:       note,
	}
	total := score.Total(r)
	fp := score.Fingerprint(r)

	a := Assessment{
		Subject:     subject,
		Reviewer:    caller,
		Tests:       score.Clamp(tests),
		Docs:        score.Clamp(docs),
		Repro:       score.Clamp(repro),
		Deployment:  score.Clamp(deployment),
		Note:        note,
		Total:       total,
		Fingerprint: fp,
	}
	assessments = append(assessments, a)
	seen[key] = true

	agg := bySubject[subject]
	if agg == nil {
		agg = &aggregate{}
		bySubject[subject] = agg
	}
	agg.Sum += total
	agg.Count++
	agg.Last = total

	return "ok: score=" + strconv.Itoa(total) + " fingerprint=" + fp
}

// Average returns the integer average score for a subject, or -1 if unknown.
func Average(subject string) int {
	agg := bySubject[subject]
	if agg == nil || agg.Count == 0 {
		return -1
	}
	return agg.Sum / agg.Count
}

// Count returns the number of assessments recorded for a subject.
func Count(subject string) int {
	agg := bySubject[subject]
	if agg == nil {
		return 0
	}
	return agg.Count
}

// Total assessments across all subjects.
func TotalAssessments() int {
	return len(assessments)
}

// AssessmentAt returns the assessment at index i, or an empty struct if out
// of range. Exposed so clients can audit individual submissions.
func AssessmentAt(i int) Assessment {
	if i < 0 || i >= len(assessments) {
		return Assessment{}
	}
	return assessments[i]
}

// HasAssessed reports whether a reviewer already assessed a subject.
func HasAssessed(reviewer, subject string) bool {
	return seen[seenKey(reviewer, subject)]
}

// rankingRow is a sortable leaderboard entry.
type rankingRow struct {
	Subject string
	Avg     int
	Count   int
}

// ranking collects all subjects into rows for sorting.
func ranking() []rankingRow {
	rows := make([]rankingRow, 0, len(bySubject))
	for subject, agg := range bySubject {
		if agg.Count == 0 {
			continue
		}
		rows = append(rows, rankingRow{Subject: subject, Avg: agg.Sum / agg.Count, Count: agg.Count})
	}
	return rows
}

// Best returns the subject with the highest average score.
// Ties break by subject path lexicographically for determinism.
func Best() string {
	rows := ranking()
	best := ""
	bestAvg := -1
	for _, r := range rows {
		if r.Avg > bestAvg || (r.Avg == bestAvg && best != "" && r.Subject < best) {
			best = r.Subject
			bestAvg = r.Avg
		}
	}
	return best
}

// Render produces the gnoweb page: a leaderboard plus recent assessments.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# RealmQuality registry\n\n")
	b.WriteString("On-chain quality signals for gno.land realms. Scores are integer-weighted (tests 30 / docs 15 / reproducibility 25 / deployment 30) and stored with a SHA-256 content fingerprint.\n\n")

	rows := ranking()
	b.WriteString("## Leaderboard\n\n")
	if len(rows) == 0 {
		b.WriteString("_No assessments yet._\n\n")
	} else {
		b.WriteString("| Subject | Avg | Reviews |\n|---|---:|---:|\n")
		// simple insertion sort by avg desc, then subject asc
		for i := 1; i < len(rows); i++ {
			for j := i; j > 0; j-- {
				a, prev := rows[j], rows[j-1]
				if a.Avg > prev.Avg || (a.Avg == prev.Avg && a.Subject < prev.Subject) {
					rows[j], rows[j-1] = prev, a
				} else {
					break
				}
			}
		}
		for _, r := range rows {
			b.WriteString("| ")
			b.WriteString(r.Subject)
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(r.Avg))
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(r.Count))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Recent assessments\n\n")
	n := len(assessments)
	if n == 0 {
		b.WriteString("_None yet._\n")
	} else {
		start := n - 10
		if start < 0 {
			start = 0
		}
		b.WriteString("| Reviewer | Subject | Score | Fingerprint |\n|---|---|---:|---|\n")
		for i := n - 1; i >= start; i-- {
			a := assessments[i]
			b.WriteString("| ")
			b.WriteString(a.Reviewer)
			b.WriteString(" | ")
			b.WriteString(a.Subject)
			b.WriteString(" | ")
			b.WriteString(strconv.Itoa(a.Total))
			b.WriteString(" | ")
			fp := a.Fingerprint
			if len(fp) > 12 {
				fp = fp[:12]
			}
			b.WriteString(fp)
			b.WriteString(" |\n")
		}
	}
	return b.String()
}
