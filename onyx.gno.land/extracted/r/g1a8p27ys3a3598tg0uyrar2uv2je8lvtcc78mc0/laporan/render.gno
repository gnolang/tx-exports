package laporan

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const pageSize = 20

// Render serves the realm's pages on gnoweb:
//
//	(empty)          home, newest lines first
//	p/<n>            page n of the line list
//	l/<id>           one line: seats and reports
//	l/<id>/p/<n>     page n of that line's reports
//	r/<id>           one report: status, hash and full history
//	a/<address>      what is waiting on an address
//	help             how to use the realm from gnokey
func Render(path string) string {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome(1)
	}

	parts := strings.Split(path, "/")
	switch {
	case parts[0] == "help" && len(parts) == 1:
		return renderHelp()
	case len(parts) == 1 && (path == "l" || path == "r"):
		return renderHome(1) // gnoweb's breadcrumbs link here
	case parts[0] == "p" && len(parts) == 2:
		if n, ok := parseID(parts[1]); ok {
			return renderHome(int(n))
		}
	case parts[0] == "l" && len(parts) == 2:
		if id, ok := parseID(parts[1]); ok {
			return renderLine(id, 1)
		}
	case parts[0] == "l" && len(parts) == 4 && parts[2] == "p":
		id, ok1 := parseID(parts[1])
		n, ok2 := parseID(parts[3])
		if ok1 && ok2 {
			return renderLine(id, int(n))
		}
	case parts[0] == "r" && len(parts) == 2:
		if id, ok := parseID(parts[1]); ok {
			return renderReport(id)
		}
	case parts[0] == "a" && len(parts) == 2:
		return renderInbox(parts[1])
	}
	return "# Not found\n\nThere is no page here. Go back to the [list of lines](" + link("") + ").\n"
}

func renderHome(page int) string {
	var b strings.Builder
	b.WriteString("# Laporan\n\n")
	b.WriteString("Reporting lines on chain. A report goes up one seat at a time, and a correction comes back down. ")
	b.WriteString("Nobody can skip a seat or change what was said, and each step is signed by the address that took it.\n\n")
	b.WriteString("A seat can be held by a person, an AI agent with its own key, or another realm. ")
	b.WriteString("[How to use it](" + link("help") + ")\n\n")
	b.WriteString(plural(lastLine, "line") + ", " + plural(lastReport, "report") + " filed.\n\n")

	if lastLine == 0 {
		b.WriteString("No lines yet. [Create the first one](" + txlink("CreateLine") + ").\n")
		return b.String()
	}

	b.WriteString("## Lines\n\n")
	b.WriteString("| # | Line | Seats, bottom to top | Open | Filed |\n|---|---|---|---|---|\n")
	offset, pages := paginate(lines.Size(), &page)
	lines.ReverseIterateByOffset(offset, pageSize, func(_ string, v any) bool {
		l := v.(*line)
		roles := make([]string, len(l.seats))
		for i, s := range l.seats {
			roles[i] = s.role
		}
		b.WriteString("| " + utoa(l.id) +
			" | [" + sanitize.TableCell(l.name) + "](" + link("l/"+utoa(l.id)) + ")" +
			" | " + sanitize.TableCell(strings.Join(roles, " > ")) +
			" | " + strconv.Itoa(l.open.Size()) +
			" | " + strconv.Itoa(l.all.Size()) + " |\n")
		return false
	})
	b.WriteString(pager("p/", page, pages))
	b.WriteString("\n[Create a line](" + txlink("CreateLine") + ")\n")
	return b.String()
}

func renderLine(id uint64, page int) string {
	v := lines.Get(key(id))
	if v == nil {
		return "# Line " + utoa(id) + " not found\n\nSee the [list of lines](" + link("") + ").\n"
	}
	l := v.(*line)

	waiting := make([]int, len(l.seats))
	l.open.Iterate("", "", func(reportKey string, _ any) bool {
		waiting[reports.Get(reportKey).(*report).at]++
		return false
	})

	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(l.name) + "\n\n")
	b.WriteString("Line " + utoa(l.id) + ", opened " + date(l.created) + " UTC. ")
	b.WriteString("Owner: " + addrLink(l.owner) + ". The owner assigns seats and cannot act on a report without holding one.\n\n")

	b.WriteString("## Seats\n\n")
	b.WriteString("| Seat | Role | Holder | Can | Waiting |\n|---|---|---|---|---|\n")
	top := len(l.seats) - 1
	for i, s := range l.seats {
		can := "forward, send back"
		switch i {
		case 0:
			can = "file, revise"
		case top:
			can = "accept, send back"
		}
		b.WriteString("| " + strconv.Itoa(i) +
			" | " + sanitize.TableCell(s.role) +
			" | " + addrLink(s.holder) +
			" | " + can +
			" | " + strconv.Itoa(waiting[i]) + " |\n")
	}

	if n := len(l.changes); n > 0 {
		b.WriteString("\n## Seat handovers\n\n")
		for i := n - 1; i >= 0 && i >= n-pageSize; i-- {
			c := l.changes[i]
			b.WriteString("- **" + sanitize.InlineText(l.seats[c.seat].role) + "** went from " + addrLink(c.from) + " to " + addrLink(c.to) +
				"\\\n  " + stamp(c.time, c.height) + ", by " + addrLink(c.by) + "\n")
		}
		if n > pageSize {
			b.WriteString("\nShowing the latest " + strconv.Itoa(pageSize) + " of " + strconv.Itoa(n) + ".\n")
		}
	}

	b.WriteString("\n## Reports\n\n")
	if l.all.Size() == 0 {
		b.WriteString("Nothing filed yet. The " + sanitize.InlineText(l.seats[0].role) + " seat can [file a report](" + txlink("File", "lineID", utoa(l.id)) + ").\n")
		return b.String()
	}
	b.WriteString("| # | Summary | Status | Revision |\n|---|---|---|---|\n")
	offset, pages := paginate(l.all.Size(), &page)
	l.all.ReverseIterateByOffset(offset, pageSize, func(reportKey string, _ any) bool {
		r := reports.Get(reportKey).(*report)
		b.WriteString("| [" + utoa(r.id) + "](" + link("r/"+utoa(r.id)) + ")" +
			" | " + sanitize.TableCell(r.summary) +
			" | " + sanitize.TableCell(statusText(l, r)) +
			" | " + strconv.Itoa(r.revision) + " |\n")
		return false
	})
	b.WriteString(pager("l/"+utoa(l.id)+"/p/", page, pages))
	b.WriteString("\n[File a report](" + txlink("File", "lineID", utoa(l.id)) + ")\n")
	return b.String()
}

func renderReport(id uint64) string {
	v := reports.Get(key(id))
	if v == nil {
		return "# Report " + utoa(id) + " not found\n\nSee the [list of lines](" + link("") + ").\n"
	}
	r := v.(*report)
	l := lines.Get(key(r.lineID)).(*line)
	rid := utoa(r.id)

	var b strings.Builder
	b.WriteString("# Report " + rid + "\n\n")
	b.WriteString("Line: [" + sanitize.InlineText(l.name) + "](" + link("l/"+utoa(l.id)) + ")\n\n")
	b.WriteString("Status: **" + sanitize.InlineText(statusText(l, r)) + "**, revision " + strconv.Itoa(r.revision) + "\n\n")

	b.WriteString("## Current revision\n\n")
	b.WriteString("> " + sanitize.TableCell(r.summary) + "\n\n")
	b.WriteString("SHA-256 of the full report: `" + r.hash + "`\n\n")
	b.WriteString("The full text is kept off chain. Hash the copy you were given and compare it with this value before you act on it.\n\n")

	b.WriteString("## Next step\n\n")
	switch r.status {
	case accepted:
		b.WriteString("None. The report is accepted and can no longer change.\n\n")
	case returned:
		b.WriteString(sanitize.InlineText(l.seats[0].role) + " (" + addrLink(l.seats[0].holder) + ") can [revise](" + txlink("Revise", "reportID", rid) + ") it.\n\n")
	default:
		s := l.seats[r.at]
		b.WriteString(sanitize.InlineText(s.role) + " (" + addrLink(s.holder) + ") can ")
		if r.at == len(l.seats)-1 {
			b.WriteString("[accept](" + txlink("Accept", "reportID", rid) + ")")
		} else {
			b.WriteString("[forward](" + txlink("Forward", "reportID", rid) + ")")
		}
		b.WriteString(" it or [send it back](" + txlink("SendBack", "reportID", rid) + ").\n\n")
	}

	b.WriteString("## History\n\n")
	for i, e := range r.history {
		b.WriteString(strconv.Itoa(i+1) + ". **" + sanitize.InlineText(e.role) + "** " + e.action)
		if e.note != "" {
			b.WriteString(": " + sanitize.InlineText(e.note))
		}
		if e.hash != "" {
			b.WriteString(" (hash `" + e.hash[:12] + "`)")
		}
		b.WriteString("\\\n   " + stamp(e.time, e.height) + ", by " + addrLink(e.by) + "\n")
	}
	return b.String()
}

func renderInbox(raw string) string {
	addr := address(sanitize.BechString(raw, "g"))
	if !addr.IsValid() {
		return "# Not an address\n\nThis page needs a `g1...` address after `a/`.\n"
	}

	var b strings.Builder
	b.WriteString("# Inbox\n\n`" + addr.String() + "`\n\n")

	b.WriteString("## Waiting on this address\n\n")
	ids := inbox(addr)
	if len(ids) == 0 {
		b.WriteString("Nothing is waiting.\n\n")
	} else {
		b.WriteString("| # | Line | Summary | Status |\n|---|---|---|---|\n")
		for _, id := range ids {
			r := reports.Get(key(id)).(*report)
			l := lines.Get(key(r.lineID)).(*line)
			b.WriteString("| [" + utoa(r.id) + "](" + link("r/"+utoa(r.id)) + ")" +
				" | " + sanitize.TableCell(l.name) +
				" | " + sanitize.TableCell(r.summary) +
				" | " + sanitize.TableCell(statusText(l, r)) + " |\n")
		}
		if len(ids) == maxInbox {
			b.WriteString("\nOnly the oldest " + strconv.Itoa(maxInbox) + " are listed.\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Seats held\n\n")
	sv := seated.Get(addr.String())
	if sv == nil {
		b.WriteString("This address holds no seat.\n")
		return b.String()
	}
	b.WriteString("| Line | Seat | Role |\n|---|---|---|\n")
	sv.(*avl.Tree).Iterate("", "", func(lineKey string, _ any) bool {
		l := lines.Get(lineKey).(*line)
		for i, s := range l.seats {
			if s.holder == addr {
				b.WriteString("| [" + sanitize.TableCell(l.name) + "](" + link("l/"+utoa(l.id)) + ")" +
					" | " + strconv.Itoa(i) +
					" | " + sanitize.TableCell(s.role) + " |\n")
			}
		}
		return false
	})
	return b.String()
}

func renderHelp() string {
	remote := "<rpc>"
	switch runtime.ChainID() {
	case "gnoland-1":
		remote = "https://rpc.gno.land:443"
	case "onyx-1":
		remote = "https://rpc.onyx.testnets.gno.land:443"
	case "dev":
		remote = "http://localhost:26657"
	}
	pkg := runtime.ChainDomain() + base
	call := func(fn, args string) string {
		return "```\ngnokey maketx call \\\n  -pkgpath " + pkg + " \\\n  -func " + fn + " \\\n  " +
			strings.ReplaceAll(args, " -args ", " \\\n  -args ") +
			" \\\n  -gas-fee 20000ugnot -gas-wanted 20000000 \\\n  -chainid " + runtime.ChainID() + " -remote " + remote + " \\\n  <key>\n```\n\n"
	}
	query := func(expr string) string {
		return "```\ngnokey query vm/qeval -remote " + remote + " \\\n  -data '" + pkg + "." + expr + "'\n```\n\n"
	}

	var b strings.Builder
	b.WriteString("# How to use Laporan\n\n")
	b.WriteString("[Back to the lines](" + link("") + ")\n\n")

	b.WriteString("## The rules\n\n")
	b.WriteString("1. A line has 2 to 8 seats, listed from the bottom up. Each seat is one address.\n")
	b.WriteString("2. Seat 0 files a report: a summary of up to 280 bytes and the SHA-256 of the full text.\n")
	b.WriteString("3. The report waits on seat 1. Each seat forwards it one seat up or sends it back with a note.\n")
	b.WriteString("4. Only the top seat can accept, and an accepted report can no longer change.\n")
	b.WriteString("5. A report that was sent back waits on seat 0. A revision starts again at seat 1.\n")
	b.WriteString("6. The line owner can hand a seat to another address. Each handover is listed on the line's page.\n\n")
	b.WriteString("Everything stored here is public and permanent. Keep secrets out of summaries and notes.\n\n")

	b.WriteString("## Open a line\n\n")
	b.WriteString(call("CreateLine", "-args 'Video crew' -args 'Worker:g1...,Lead:g1...,Boss:g1...'"))

	b.WriteString("## File a report\n\n")
	b.WriteString("Hash the full report first, for example with `sha256sum report.md`.\n\n")
	b.WriteString(call("File", "-args 1 -args 'First cut is ready' -args <sha256>"))

	b.WriteString("## Act on a report\n\n")
	b.WriteString(call("Forward", "-args 1 -args 'Evidence checked'"))
	b.WriteString(call("SendBack", "-args 1 -args 'Audio clips at 0:42'"))
	b.WriteString(call("Accept", "-args 1 -args 'Ship it'"))
	b.WriteString(call("Revise", "-args 1 -args 'First cut, audio fixed' -args <sha256>"))

	b.WriteString("## Read without a transaction\n\n")
	b.WriteString("An agent can poll its inbox on a line it trusts and get back the IDs of the reports that wait on it. Anyone can open a line that seats your address, so `Inbox`, which covers every line, can list reports from strangers.\n\n")
	b.WriteString(query("LineInbox(1, \"g1...\")"))
	b.WriteString(query("Inbox(\"g1...\")"))
	b.WriteString(query("StatusOf(1)"))
	b.WriteString(query("AwaitingOf(1)"))
	b.WriteString(query("HashOf(1)"))

	b.WriteString("## Manage seats\n\n")
	b.WriteString(call("Reassign", "-args 1 -args 0 -args g1..."))
	b.WriteString(call("TransferLine", "-args 1 -args g1..."))
	return b.String()
}

func statusText(l *line, r *report) string {
	switch r.status {
	case accepted:
		return "accepted"
	case returned:
		return "sent back to " + l.seats[0].role
	default:
		return "waiting on " + l.seats[r.at].role
	}
}

// link returns the gnoweb URL of one of this realm's pages.
func link(route string) string {
	if route == "" {
		return base
	}
	return base + ":" + route
}

// txlink returns the gnoweb URL of the form that calls fn, with args given
// as name, value pairs. Values must already be safe to put in a URL.
func txlink(fn string, args ...string) string {
	u := base + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		u += "&" + args[i] + "=" + args[i+1]
	}
	return u
}

func addrLink(a address) string {
	s := a.String()
	short := s
	if len(s) > 16 {
		short = s[:8] + "..." + s[len(s)-4:]
	}
	return "[`" + short + "`](" + link("a/"+s) + ")"
}

func stamp(unix, height int64) string {
	return date(unix) + " UTC, block " + strconv.FormatInt(height, 10)
}

func plural(n uint64, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return utoa(n) + " " + noun + "s"
}

func date(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04")
}

// paginate clamps *page to the valid range and returns the offset of its
// first item and the number of pages.
func paginate(total int, page *int) (offset, pages int) {
	pages = (total + pageSize - 1) / pageSize
	if pages == 0 {
		pages = 1
	}
	if *page < 1 {
		*page = 1
	}
	if *page > pages {
		*page = pages
	}
	return (*page - 1) * pageSize, pages
}

func pager(prefix string, page, pages int) string {
	if pages <= 1 {
		return ""
	}
	out := "\nPage " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + "."
	if page > 1 {
		out += " [Newer](" + link(prefix+strconv.Itoa(page-1)) + ")"
	}
	if page < pages {
		out += " [Older](" + link(prefix+strconv.Itoa(page+1)) + ")"
	}
	return out + "\n"
}

func parseID(s string) (uint64, bool) {
	if s == "" || len(s) > 19 {
		return 0, false
	}
	n, err := strconv.ParseUint(s, 10, 64)
	if err != nil || n == 0 {
		return 0, false
	}
	return n, true
}
