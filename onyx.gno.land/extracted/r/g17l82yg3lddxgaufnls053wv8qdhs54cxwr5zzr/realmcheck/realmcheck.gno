package realmcheck

import "strconv"

// Report is one public audit of a Gno.land realm.
type Report struct {
	ID      int
	Target  string
	Score   int
	Passed  string // comma-separated check names that passed
	Failed  string // comma-separated check names that failed
	Auditor string // bech32 address of the account that submitted the report
}

var reports []Report

// checkScore panics unless score is a valid 0-100 audit score.
// Kept as a plain (non-crossing) helper so it can be unit-tested.
func checkScore(score int) {
	if score < 0 || score > 100 {
		panic("score out of range 0-100")
	}
}
// "gno.land/r/g1.../counter"). Score must be 0-100. Returns the report ID.
// Anyone may submit; the auditor address is taken from the live crossing
// frame, never from a parameter, so it cannot be spoofed.
func SubmitReport(cur realm, target string, score int, passed string, failed string) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if target == "" {
		panic("empty target")
	}
	checkScore(score)
	auditor := string(cur.Previous().Address())
	id := len(reports)
	reports = append(reports, Report{
		ID:      id,
		Target:  target,
		Score:   score,
		Passed:  passed,
		Failed:  failed,
		Auditor: auditor,
	})
	return id
}

// ReportCount returns how many audit reports are stored.
func ReportCount() int {
	return len(reports)
}

// ReportString returns one report as a single line, or "not found".
func ReportString(id int) string {
	if id < 0 || id >= len(reports) {
		return "not found"
	}
	r := reports[id]
	return "Report #" + strconv.Itoa(r.ID) +
		" target=" + r.Target +
		" score=" + strconv.Itoa(r.Score) +
		" auditor=" + r.Auditor +
		" passed=[" + r.Passed + "]" +
		" failed=[" + r.Failed + "]"
}

// Latest returns the most recent report, or "none yet".
func Latest() string {
	if len(reports) == 0 {
		return "none yet"
	}
	return ReportString(len(reports) - 1)
}

func Render(path string) string {
	out := "# RealmCheck\n\n"
	out += "Public audit reports for Gno.land realms. "
	out += "Each report scores a realm on a small set of automated checks "
	out += "(live page, Render output, source files, tests, crossing functions, imports).\n\n"
	out += "Total reports: " + strconv.Itoa(len(reports)) + "\n\n"
	if len(reports) == 0 {
		out += "No reports yet. Run the auditor (see the README) to submit one.\n"
		return out
	}
	// Newest first, at most 10.
	start := len(reports) - 1
	end := 0
	if len(reports) > 10 {
		end = len(reports) - 10
	}
	for i := start; i >= end; i-- {
		out += "- " + ReportString(i) + "\n"
	}
	return out
}
