package recall

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-recall001/notice/v1"
)

// maxPage bounds every paged query.
const maxPage = 50

// StatsJSON returns the totals shown on the front page.
func StatsJSON() string {
	return `{"paths":` + strconv.Itoa(entries.Size()) +
		`,"notices":` + strconv.Itoa(feed.Size()) +
		`,"reports":` + strconv.Itoa(reports.Size()) + `}`
}

// PathJSON returns everything known about a path: the status in force, the end
// of its successor chain, its history and its latest reports.
func PathJSON(path string) string {
	status := Get(path)
	history := []string{}
	for _, s := range History(path) {
		history = append(history, statusJSON(s))
	}
	claims := []string{}
	if onPath, _ := reportsByPath.Get(path).(*avl.Tree); onPath != nil {
		onPath.ReverseIterateByOffset(0, maxPage, func(_ string, v any) bool {
			claims = append(claims, reportJSON(v.(*report)))
			return false
		})
	}
	return `{"status":` + statusJSON(status) +
		`,"latest":` + statusJSON(Latest(path)) +
		`,"history":[` + strings.Join(history, ",") +
		`],"reports":[` + strings.Join(claims, ",") + `]}`
}

// NoticesJSON returns notices across all paths, newest first.
func NoticesJSON(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	items := []string{}
	feed.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, statusJSON(feedStatus(v.(feedItem))))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

// ReportsJSON returns reports across all paths, newest first.
func ReportsJSON(offset, limit int) string {
	offset, limit = clampPage(offset, limit)
	items := []string{}
	reports.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		items = append(items, reportJSON(v.(*report)))
		return false
	})
	return "[" + strings.Join(items, ",") + "]"
}

func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > maxPage {
		limit = maxPage
	}
	return offset, limit
}

func feedStatus(f feedItem) notice.Status {
	return entries.Get(f.path).(*entry).revisions[f.revision-1]
}

func statusJSON(s notice.Status) string {
	return `{"path":` + quoteJSON(s.Path) +
		`,"level":` + quoteJSON(s.Level.String()) +
		`,"reason":` + quoteJSON(s.Reason) +
		`,"successor":` + quoteJSON(s.Successor) +
		`,"revision":` + strconv.Itoa(s.Revision) +
		`,"by":` + quoteJSON(s.IssuedBy.String()) +
		`,"height":` + strconv.FormatInt(s.Height, 10) +
		`,"time":` + strconv.FormatInt(s.Time, 10) + `}`
}

func reportJSON(r *report) string {
	return `{"id":` + strconv.Itoa(r.id) +
		`,"path":` + quoteJSON(r.path) +
		`,"severity":` + quoteJSON(r.severity) +
		`,"summary":` + quoteJSON(r.summary) +
		`,"link":` + quoteJSON(r.link) +
		`,"by":` + quoteJSON(r.reporter.String()) +
		`,"height":` + strconv.FormatInt(r.height, 10) +
		`,"time":` + strconv.FormatInt(r.time, 10) +
		`,"withdrawn":` + strconv.FormatBool(r.withdrawn) +
		`,"answer":` + quoteJSON(r.answer) +
		`,"answerNote":` + quoteJSON(r.answerNote) +
		`,"answeredBy":` + quoteJSON(r.answeredBy.String()) +
		`,"answeredAt":` + strconv.FormatInt(r.answeredAt, 10) + `}`
}
