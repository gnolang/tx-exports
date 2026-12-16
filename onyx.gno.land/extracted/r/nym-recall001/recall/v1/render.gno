package recall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-recall001/notice/v1"
)

const (
	self     = "/r/nym-recall001/recall/v1"
	pageSize = 10
)

// Render serves the gnoweb pages:
//
//	""            front page
//	"notices/2"   second page of notices
//	"reports/1"   first page of reports
//	"gno.land/…"  everything about one package path
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if page, ok := pageOf(path, "notices"); ok {
		return "# Notices\n\n[Recall](" + self + ") / Notices\n\n" + renderNotices(page) +
			pager("notices", page, feed.Size())
	}
	if page, ok := pageOf(path, "reports"); ok {
		return "# Reports\n\n[Recall](" + self + ") / Reports\n\n" + claimWarning + renderReports(reports, page) +
			pager("reports", page, reports.Size())
	}
	if _, err := notice.ParsePath(path); err != nil {
		return "# Not found\n\nThat is " + escape(err.Error()) + "\\.\n\n[Back to Recall](" + self + ")\n"
	}
	return renderPath(path)
}

const claimWarning = "> Reports are claims by their authors. Recall does not verify them, and they never affect `Guard`.\n\n"

func renderHome() string {
	out := "# Recall\n\n" +
		"**Published code cannot be changed. Its publisher can still warn you.**\n\n" +
		"Publishers use Recall to deprecate or recall their own packages and point to a replacement. " +
		"Realms call `Guard` so they stop before running on a recalled dependency.\n\n" +
		strconv.Itoa(entries.Size()) + " paths with notices · " +
		strconv.Itoa(feed.Size()) + " notices · " +
		strconv.Itoa(reports.Size()) + " reports\n\n" +
		"## Latest notices\n\n" + renderNotices(1)
	if feed.Size() > pageSize {
		out += "[All notices](" + self + ":notices/1)\n\n"
	}
	out += "[Reports from the community](" + self + ":reports/1)\n\n" +
		"## Look up a package\n\n" +
		"Add its full path after a colon, for example [" + self[1:] + ":gno.land/p/nt/avl/v0](" + self + ":gno.land/p/nt/avl/v0).\n\n" +
		"## Protect your realm\n\n" +
		"```go\nimport \"gno.land/r/nym-recall001/recall/v1\"\n\n" +
		"func Deposit(cur realm) {\n\trecall.Guard(\"gno.land/p/alice/math/v1\") // stops here once alice recalls it\n\t// ...\n}\n```\n\n" +
		"Guard the way in, never the way out: users must always be able to withdraw.\n\n" +
		"## Issue a notice\n\n" +
		"You can issue notices for any path under your own address or registered name.\n\n" +
		"- [Deprecate a package](" + self + "$help&func=Deprecate)\n" +
		"- [Recall a package](" + self + "$help&func=Recall)\n" +
		"- [Reinstate a package](" + self + "$help&func=Reinstate)\n" +
		"- [Report a problem in someone else's package](" + self + "$help&func=Report)\n"
	return out
}

func renderPath(path string) string {
	s := Get(path)
	out := "# " + escape(strings.TrimPrefix(path, "gno.land")) + "\n\n" +
		"[Recall](" + self + ") / [View the code](" + strings.TrimPrefix(path, "gno.land") + ")\n\n"

	switch {
	case s.Revision == 0:
		out += "**No notice.** The publisher has not issued a warning here. That does not mean the code is safe.\n\n"
	case s.Level == notice.Active:
		out += "**Reinstated.** " + escape(s.Reason) + "\n\n"
	default:
		out += "> **" + label(s.Level) + "** by its publisher on " + date(s.Time) + "\n>\n> " + escape(s.Reason) + "\n\n"
	}
	if s.Successor != "" {
		out += "**Use instead:** " + pathLink(s.Successor) + "\n\n"
		if end := Latest(path); end.Path != s.Successor || end.Level != notice.Active {
			out += "**End of the chain:** " + pathLink(end.Path) + " (" + end.Level.String() + ")\n\n"
		}
	}

	if history := History(path); len(history) > 0 {
		out += "## History\n\n| Revision | Date | Notice | Reason |\n|---|---|---|---|\n"
		// The newest 50 are enough for a page; History has them all.
		for i := len(history) - 1; i >= 0 && i >= len(history)-maxPage; i-- {
			h := history[i]
			out += "| " + strconv.Itoa(h.Revision) + " | " + date(h.Time) + " | " + label(h.Level) + " | " + escape(h.Reason) + " |\n"
		}
		out += "\n"
	}

	out += "## Reports\n\n" + claimWarning
	onPath, _ := reportsByPath.Get(path).(*avl.Tree)
	if onPath == nil {
		out += "No reports.\n\n"
	} else {
		out += renderReports(onPath, 1)
		if onPath.Size() > pageSize {
			out += "Showing the latest " + strconv.Itoa(pageSize) + " of " + strconv.Itoa(onPath.Size()) + ".\n\n"
		}
	}
	return out +
		"[Report a problem](" + self + "$help&func=Report&path=" + path + ") · " +
		"[Issue a recall](" + self + "$help&func=Recall&path=" + path + ")\n"
}

func renderNotices(page int) string {
	out := ""
	feed.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		s := feedStatus(v.(feedItem))
		out += "**" + label(s.Level) + "** " + pathLink(s.Path) + " · " + date(s.Time) + "\n\n" + escape(s.Reason) + "\n\n"
		if s.Successor != "" {
			out += "Use " + pathLink(s.Successor) + "\n\n"
		}
		out += "---\n\n"
		return false
	})
	if out == "" {
		return "No notices here.\n\n"
	}
	return out
}

func renderReports(from *avl.Tree, page int) string {
	out := ""
	from.ReverseIterateByOffset((page-1)*pageSize, pageSize, func(_ string, v any) bool {
		r := v.(*report)
		out += "**#" + strconv.Itoa(r.id) + " · " + r.severity + "** " + pathLink(r.path) + " · " + date(r.time)
		if r.withdrawn {
			out += " · withdrawn"
		}
		out += "\n\n" + escape(r.summary) + "\n\n"
		if r.link != "" {
			out += "[Details](" + r.link + ")\n\n"
		}
		out += "Filed by `" + r.reporter.String() + "`\n\n"
		if r.answer != "" {
			out += "> **Publisher: " + r.answer + ".** " + escape(r.answerNote) + "\n\n"
		}
		out += "---\n\n"
		return false
	})
	if out == "" {
		return "No reports here.\n\n"
	}
	return out
}

// pageOf parses "<section>" or "<section>/<page>".
func pageOf(path, section string) (int, bool) {
	if path == section {
		return 1, true
	}
	if !strings.HasPrefix(path, section+"/") {
		return 0, false
	}
	n, err := strconv.Atoi(path[len(section)+1:])
	if err != nil || n < 1 || n > 1000000 {
		return 1, true
	}
	return n, true
}

func pager(section string, page, total int) string {
	out := ""
	if page > 1 {
		out += "[Newer](" + self + ":" + section + "/" + strconv.Itoa(page-1) + ") "
	}
	if page*pageSize < total {
		out += "[Older](" + self + ":" + section + "/" + strconv.Itoa(page+1) + ")"
	}
	return out + "\n"
}

func pathLink(path string) string {
	return "[" + escape(path) + "](" + self + ":" + path + ")"
}

func label(l notice.Level) string {
	switch l {
	case notice.Active:
		return "Reinstated"
	case notice.Deprecated:
		return "Deprecated"
	case notice.Recalled:
		return "Recalled"
	}
	return "Unknown"
}

func date(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}
