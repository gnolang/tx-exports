package recall

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

// report is a claim by anyone about a path, with the publisher's answer.
type report struct {
	id       int
	path     string
	severity string // low, medium, high or critical
	summary  string
	link     string // optional https link to the details
	reporter address
	height   int64
	time     int64

	withdrawn bool

	answer     string // "", acknowledged, disputed or fixed
	answerNote string
	answeredBy address
	answeredAt int64
}

var (
	reports       = avl.NewTree() // sequence key -> *report
	reportsByPath = avl.NewTree() // path -> *avl.Tree of sequence key -> *report
	openReports   = avl.NewTree() // "path reporter" -> report id
)

// Report files a claim about any path and returns its number. Each address can
// have one standing report per path; withdraw it to file another.
// severity is low, medium, high or critical. link is optional.
func Report(cur realm, path, severity, summary, link string) int {
	mustParse(path)
	switch severity {
	case "low", "medium", "high", "critical":
	default:
		panic("recall: severity must be low, medium, high or critical")
	}
	checkText("summary", summary, 10, 280)
	checkLink(link)

	reporter := cur.Previous().Address()
	key := path + " " + reporter.String()
	if openReports.Has(key) {
		panic("recall: you already have a standing report on " + path)
	}

	r := &report{
		id:       reports.Size() + 1,
		path:     path,
		severity: severity,
		summary:  summary,
		link:     link,
		reporter: reporter,
		height:   runtime.ChainHeight(),
		time:     time.Now().Unix(),
	}
	reports.Set(seqKey(r.id), r)
	openReports.Set(key, r.id)
	onPath, _ := reportsByPath.Get(path).(*avl.Tree)
	if onPath == nil {
		onPath = avl.NewTree()
		reportsByPath.Set(path, onPath)
	}
	onPath.Set(seqKey(r.id), r)

	chain.Emit("Report",
		"id", strconv.Itoa(r.id),
		"path", path,
		"severity", severity,
		"by", reporter.String(),
	)
	return r.id
}

// WithdrawReport takes back a report. Only its author can do this. The report
// stays visible, marked as withdrawn.
func WithdrawReport(cur realm, id int) {
	r := mustReport(id)
	if cur.Previous().Address() != r.reporter {
		panic("recall: only the author can withdraw a report")
	}
	if r.withdrawn {
		panic("recall: report is already withdrawn")
	}
	r.withdrawn = true
	openReports.Remove(r.path + " " + r.reporter.String())
	chain.Emit("ReportWithdrawn", "id", strconv.Itoa(id), "path", r.path)
}

// Answer records the publisher's reply to a report: acknowledged, disputed or
// fixed. A later answer replaces an earlier one.
func Answer(cur realm, id int, answer, note string) {
	r := mustReport(id)
	caller := cur.Previous().Address()
	if !Controls(caller, mustParse(r.path).Namespace) {
		panic("recall: only the publisher of " + r.path + " can answer")
	}
	if r.withdrawn {
		panic("recall: report is withdrawn")
	}
	switch answer {
	case "acknowledged", "disputed", "fixed":
	default:
		panic("recall: answer must be acknowledged, disputed or fixed")
	}
	checkText("note", note, 1, 280)
	r.answer = answer
	r.answerNote = note
	r.answeredBy = caller
	r.answeredAt = time.Now().Unix()
	chain.Emit("ReportAnswered", "id", strconv.Itoa(id), "path", r.path, "answer", answer)
}

func mustReport(id int) *report {
	r, _ := reports.Get(seqKey(id)).(*report)
	if r == nil {
		panic("recall: no report number " + strconv.Itoa(id))
	}
	return r
}
