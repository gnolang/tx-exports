package records

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Render shows the record store in gnoweb.
//
//	""          how to read the trail, and the latest changes
//	"case/<id>" one case: current records and its full trail
func Render(path string) string {
	if strings.HasPrefix(path, "case/") {
		return renderCase(strings.TrimPrefix(path, "case/"))
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Envydia HQ Records\n\n")
	b.WriteString("Badge logs, door logs and vault entries for every case.\n\n")
	b.WriteString("**How to read the trail.** Only code can change these records, and the chain ")
	b.WriteString("writes down who did it. *Writer* is the realm that changed the record. ")
	b.WriteString("*Behind* is the realm that called the writer. A realm can give any reason it ")
	b.WriteString("likes in the note. It cannot choose what the chain writes in Writer and Behind.\n\n")
	b.WriteString("Total changes on record: " + strconv.Itoa(seq) + "\n\n")
	b.WriteString("## Latest changes\n\n")
	b.WriteString(tableHeader())
	start := seq - 15
	if start < 0 {
		start = 0
	}
	for n := seq; n > start; n-- {
		if e, ok := GetEntry(n); ok {
			b.WriteString(row(e, true))
		}
	}
	return b.String()
}

func renderCase(id string) string {
	seqs := CaseSeqs(id)
	if len(seqs) == 0 {
		return "# Case " + sanitize.InlineText(id) + "\n\nNo records for this case yet."
	}
	var b strings.Builder
	b.WriteString("# Case " + sanitize.InlineText(id) + ": records\n\n")
	b.WriteString("## Trail, oldest first\n\n")
	b.WriteString(tableHeader())
	for _, n := range seqs {
		e, _ := GetEntry(n)
		b.WriteString(row(e, false))
	}
	return b.String()
}

func tableHeader() string {
	return "| # | Case | Record | Was | Now | Writer | Behind | Note given |\n|---|---|---|---|---|---|---|---|\n"
}

func row(e Entry, withCase bool) string {
	c := cell(e.Case)
	if withCase && selfPath != "" {
		c = "[" + c + "](/r/" + strings.TrimPrefix(selfPath, "gno.land/r/") + ":case/" + e.Case + ")"
	}
	return "| " + strconv.Itoa(e.Seq) + " | " + c + " | " + cell(e.Key) + " | " + cell(e.Old) + " | " +
		cell(e.New) + " | " + short(e.Writer()) + " | " + short(e.Behind()) + " | " + cell(e.Note) + " |\n"
}

// short turns gno.land/r/<ns>/aria into "aria", keeping addresses whole.
func short(p string) string {
	if p == "" {
		return "-"
	}
	if strings.HasPrefix(p, "gno.land/") {
		return "`" + p[strings.LastIndex(p, "/")+1:] + "`"
	}
	return "`" + p + "`"
}

func cell(s string) string {
	if s == "" {
		return "-"
	}
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	return sanitize.InlineText(s)
}
