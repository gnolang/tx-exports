package roundboard

import (
	"strconv"
	"strings"

	"chain/runtime"

	core "gno.land/p/g1fk9xu66qv7pu0v4sfcj96raa82g5nw5jcs2sxl/roundboard/core"
)

// MaxPage is the last page of the board the realm draws. It keeps a page's
// offset far from overflowing; a board would need twenty billion records
// to reach it.
const MaxPage = 1000000000

// Render draws the board. Pages: the board itself and its later pages
// (page/2, page/3 and so on), one record (h/<id>), the seats (seats) and
// how to use it (help).
//
// The page name is never echoed. gnoweb renders what comes back as
// markdown, so echoing it would let a crafted address put a link or an
// image on this page.
func Render(path string) string {
	switch {
	case path == "" || path == "/" || path == "index":
		return renderBoard(1)
	case strings.HasPrefix(path, "page/"):
		n, ok := parseID(strings.TrimPrefix(path, "page/"))
		if !ok || n < 2 || n > MaxPage {
			return "No such page. The board's later pages are page/2, page/3 and so on."
		}
		return renderBoard(n)
	case strings.HasPrefix(path, "h/"):
		id, ok := parseID(strings.TrimPrefix(path, "h/"))
		if !ok {
			return "No such record. A record's page is h/ followed by its number."
		}
		return renderRecord(id)
	case path == "seats":
		return renderSeats()
	case path == "help":
		return renderHelp()
	}
	return "No such page. Try the board, `seats` or `help`."
}

// parseID reads a record or page number: one to eighteen digits, nothing
// else, so that no other character travels in a page name.
func parseID(s string) (int64, bool) {
	if len(s) < 1 || len(s) > 18 {
		return 0, false
	}
	var n int64
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int64(s[i]-'0')
	}
	return n, true
}

// renderBoard draws page n of the board; page 1 holds the newest records.
func renderBoard(n int64) string {
	height := runtime.ChainHeight()
	st := board.Stats(height)
	offset := int((n - 1) * core.DefaultLimit)
	md := "# Roundboard\n\n"
	md += "A hand-off queue. One seat posts the digest of something to do, another takes it under a lease "
	md += "and finishes it with the digest of the outcome. The board keeps identifiers and digests only.\n\n"
	md += "**" + strconv.Itoa(st.Seats) + " seats · " + strconv.Itoa(len(board.Records)) + " records · "
	md += strconv.Itoa(st.Open) + " open · " + strconv.Itoa(st.Active) + " active · " + strconv.Itoa(st.Done) + " done"
	if st.Cancelled > 0 {
		md += " · " + strconv.Itoa(st.Cancelled) + " withdrawn"
	}
	if st.Done > 0 {
		md += " · " + strconv.FormatInt(st.FinishBlocks, 10) + " blocks on average from posting to done"
	}
	if st.Bounces > 0 {
		md += " · " + strconv.FormatInt(st.Bounces, 10) + " leases ended without a result"
	}
	md += "**\n\n"
	if n > 1 {
		md += "Page " + strconv.FormatInt(n, 10) + ": the records older than those of page " + strconv.FormatInt(n-1, 10) + ".\n\n"
	}

	open := board.ListOpen(height, offset, core.DefaultLimit)
	active := board.ListActive(height, offset, core.DefaultLimit)
	finished := board.ListFinished(offset, core.DefaultLimit)

	md += "## Open\n\n"
	md += tableOpen(open, height)
	md += "\nTake one with `Accept(id)` in the Actions tab, or add one with `Post(ref, digest, leaseBlocks)`.\n\n"

	md += "## Active\n\n"
	md += tableActive(active, height)
	md += "\n## Finished\n\n"
	md += tableFinished(finished)
	md += "\n" + pageLinks(n, offset, st, len(open), len(active), len(finished)) + "\n"
	return md
}

// pageLinks draws the links under the board: the next page when a list on
// this page is full and has more records, the page before, then the seats
// and help.
func pageLinks(n int64, offset int, st core.Stats, open, active, finished int) string {
	end := offset + core.DefaultLimit
	more := (open == core.DefaultLimit && st.Open > end) ||
		(active == core.DefaultLimit && st.Active > end) ||
		(finished == core.DefaultLimit && st.Done+st.Cancelled > end)
	links := []string{}
	if more {
		links = append(links, "[Older records]("+page("page/"+strconv.FormatInt(n+1, 10))+")")
	}
	if n > 1 {
		// The page newer than page 2 is the board itself.
		newer := page("")
		if n > 2 {
			newer = page("page/" + strconv.FormatInt(n-1, 10))
		}
		links = append(links, "[Newer records]("+newer+")")
	}
	links = append(links, "[Seats]("+page("seats")+")", "[How to use it]("+page("help")+")")
	return strings.Join(links, " · ")
}

func tableOpen(recs []core.Record, height int64) string {
	if len(recs) == 0 {
		return "Nothing is waiting.\n"
	}
	md := "| # | Ref | Digest | From | Posted | Waiting |\n|---|---|---|---|---|---|\n"
	for _, r := range recs {
		md += "| " + link(r.ID) + " | " + r.Ref + " | " + short(r.Digest) + " | " + code(r.Poster)
		md += " | " + strconv.FormatInt(r.Posted, 10) + " | " + age(height-r.Posted) + " |\n"
	}
	return md
}

func tableActive(recs []core.Record, height int64) string {
	if len(recs) == 0 {
		return "Nobody is working on a record right now.\n"
	}
	md := "| # | Ref | From | Taker | Taken | Lease ends |\n|---|---|---|---|---|---|\n"
	for _, r := range recs {
		md += "| " + link(r.ID) + " | " + r.Ref + " | " + code(r.Poster) + " | " + code(r.Taker)
		md += " | " + strconv.FormatInt(r.Accepted, 10) + " | " + age(r.LeaseUntil-height) + " |\n"
	}
	return md
}

func tableFinished(recs []core.Record) string {
	if len(recs) == 0 {
		return "No record has been finished or withdrawn yet.\n"
	}
	md := "| # | Ref | From | Taker | Outcome | Closed |\n|---|---|---|---|---|---|\n"
	for _, r := range recs {
		taker, outcome := "-", "-"
		if r.Status == core.Done {
			taker, outcome = code(r.Taker), short(r.Result)
		}
		md += "| " + link(r.ID) + " | " + r.Ref + " | " + code(r.Poster) + " | " + taker
		md += " | " + outcome + " | " + strconv.FormatInt(r.Closed, 10) + " |\n"
	}
	return md
}

func renderRecord(id int64) string {
	rec, ok := board.Get(id)
	if !ok {
		return "No such record: " + strconv.FormatInt(id, 10)
	}
	status := rec.Status.String()
	if rec.Status == core.Active && runtime.ChainHeight() > rec.LeaseUntil {
		status = "Open, the lease having ended at height " + strconv.FormatInt(rec.LeaseUntil, 10) + "; the record returns to the queue on the next action or on Sweep"
	}
	md := "# Record " + link(id) + " · " + status + "\n\n"
	md += "| | |\n|---|---|\n"
	md += "| Ref | " + rec.Ref + " |\n"
	md += "| Digest | `" + rec.Digest + "` |\n"
	md += "| From | " + code(rec.Poster) + " |\n"
	if rec.Taker > 0 {
		md += "| Taker | " + code(rec.Taker) + " |\n"
	}
	md += "| Posted | height " + strconv.FormatInt(rec.Posted, 10) + " |\n"
	if rec.Accepted > 0 {
		md += "| Last taken | height " + strconv.FormatInt(rec.Accepted, 10) + " |\n"
	}
	if rec.Status == core.Active && runtime.ChainHeight() <= rec.LeaseUntil {
		md += "| Lease | " + strconv.FormatInt(rec.Lease, 10) + " blocks, until height " + strconv.FormatInt(rec.LeaseUntil, 10) + " |\n"
	}
	if rec.Bounces > 0 {
		md += "| Leases ended without a result | " + strconv.FormatInt(rec.Bounces, 10) + " |\n"
	}
	if rec.Status == core.Done {
		md += "| Result | `" + rec.Result + "` |\n"
		md += "| Finished | height " + strconv.FormatInt(rec.Closed, 10) + " |\n"
	}
	if rec.Status == core.Cancelled {
		md += "| Withdrawn | height " + strconv.FormatInt(rec.Closed, 10) + " |\n"
	}
	md += "\n## What happened\n\n"
	events := trail[id]
	if len(events) == 0 {
		md += "Nothing yet.\n"
	} else {
		md += "| Height | Seat | Account | Action |\n|---|---|---|---|\n"
		for _, e := range events {
			md += "| " + strconv.FormatInt(e.Height, 10) + " | " + e.Seat + " | `" + e.Actor + "` | " + e.What + " |\n"
		}
	}
	md += "\n[Back to the board](" + page("") + ")\n"
	return md
}

func renderSeats() string {
	rows := board.SeatStats()
	if len(rows) == 0 {
		return "# Seats\n\nNo seat yet. Register one with `Register(code)` in the Actions tab.\n"
	}
	md := "# Seats\n\n| Seat | Joined | Posted | Taken | Finished | Leases ended |\n|---|---|---|---|---|---|\n"
	for _, r := range rows {
		md += "| " + r.Code + " | " + strconv.FormatInt(r.Joined, 10) + " | " + strconv.FormatInt(r.Posts, 10)
		md += " | " + strconv.FormatInt(r.Takes, 10) + " | " + strconv.FormatInt(r.Dones, 10)
		md += " | " + strconv.FormatInt(r.Bounces, 10) + " |\n"
	}
	md += "\n[Back to the board](" + page("") + ")\n"
	return md
}

func renderHelp() string {
	md := "# How to use Roundboard\n\n"
	md += "Every action is a call signed by an account; the Actions tab of this page gives a form and the matching `gnokey` command.\n\n"
	md += "| Action | What it does |\n|---|---|\n"
	md += "| `Register(code)` | Takes a seat. One seat per account; the code is 3 to 24 lowercase letters, digits or hyphens. |\n"
	md += "| `Post(ref, digest, leaseBlocks)` | Puts a record in the queue. `ref` names it, `digest` is the SHA-256 of the work as 64 lowercase hex characters, the lease is in blocks (0 means 1000). Returns the record id. |\n"
	md += "| `Accept(id)` | Takes an open record under a lease. A seat cannot take its own record. |\n"
	md += "| `Release(id)` | Gives an active record back before the lease ends. |\n"
	md += "| `Done(id, result)` | Finishes an active record; `result` is the SHA-256 of the outcome. |\n"
	md += "| `Cancel(id)` | Withdraws an open record; only the poster can. |\n"
	md += "| `Sweep()` | Puts every record whose lease has ended back in the queue. |\n\n"
	md += "## Rules\n\n"
	md += "- A lease runs from the height of `Accept` for the record's lease blocks. On the first height after it, the record is back in the queue and can be taken by any seat but the poster. A worker that stops never blocks the work.\n"
	md += "- A refused action changes nothing: an action on a record whose lease has ended first puts that record back in the queue, and nobody acts on a lease that is already over.\n"
	md += "- A finished or withdrawn record is closed for good.\n\n"
	md += "## What goes on the chain\n\n"
	md += "Identifiers, digests and heights, nothing else. The reference names something kept elsewhere and the digest lets anyone check they have the same thing; `ref`, `digest` and `result` accept a restricted character set for that reason. Keep descriptions, names and content off the board.\n\n"
	md += "## Events\n\n"
	md += "Each action emits an event (`SeatRegistered`, `RecordPosted`, `RecordAccepted`, `RecordReleased`, `RecordFinished`, `RecordCancelled`, `BoardSwept`), so a tool can follow the board without reading its storage.\n"
	return md
}

// page is the web address of a page of this realm. gnoweb takes what comes
// after the colon as the page inside the realm; a plain relative link would
// be read as the address of another package.
func page(name string) string {
	base := "/" + strings.TrimPrefix(SelfPath, "gno.land/")
	if name == "" {
		return base
	}
	return base + ":" + name
}

// link is the link from one page of this realm to a record's page.
func link(id int64) string {
	return "[#" + strconv.FormatInt(id, 10) + "](" + page("h/"+strconv.FormatInt(id, 10)) + ")"
}

func short(digest string) string {
	if len(digest) <= 12 {
		return "`" + digest + "`"
	}
	return "`" + digest[:12] + "…`"
}

func code(seat int64) string {
	s, ok := board.SeatByID(seat)
	if !ok || seat == 0 {
		return "-"
	}
	return s.Code
}

func age(blocks int64) string {
	if blocks < 0 {
		blocks = 0
	}
	if blocks == 1 {
		return "1 block"
	}
	return strconv.FormatInt(blocks, 10) + " blocks"
}
