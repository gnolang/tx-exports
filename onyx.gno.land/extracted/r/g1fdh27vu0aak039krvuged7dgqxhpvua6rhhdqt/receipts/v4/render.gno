package receipts

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
)

const (
	homeLatest = 10 // receipts on the home page
	listLimit  = 15 // receipts per page on an event / address / hash page
	titleShown = 40 // characters of a title shown in a table row
	homeEvents = 10 // events listed on the home page
)

var router *mux.Router

func init() {
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("r/{id}", renderReceipt)
	router.HandleFunc("v/{id}/{hash}", renderVerify)
	router.HandleFunc("h/{hash}", renderHash)
	router.HandleFunc("e/{event}", renderEvent)
	router.HandleFunc("a/{addr}", renderFiler)
}

// Render is what gnoweb shows at .../receipts:<path>.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write("# Receipt Tavern\n\n")
	res.Write("Public receipts for files you sent somewhere. A receipt stores a file's **SHA-256**, ")
	res.Write("the address that recorded it, and the block it was recorded in. The file itself never goes on chain.\n\n")
	res.Write("**Check a file you have:** run `shasum -a 256 <file>` (or `sha256sum`), then open `:h/<hash>` on this page.\n\n")
	res.Write("A receipt proves the filer knew this exact file no later than that block. ")
	res.Write("It does not prove the file was accepted, and notes are self-declared.\n\n")
	res.Write("Receipts: **" + strconv.Itoa(count) + "** · events: **" + strconv.Itoa(events) + "**\n\n")

	if count == 0 {
		res.Write("_No receipts yet._\n")
		return
	}
	res.Write("## Latest\n\n")
	ids := []int{}
	for id := count; id >= 1 && len(ids) < homeLatest; id-- {
		ids = append(ids, id)
	}
	writeTable(res, ids)

	res.Write("\n## Events\n\n")
	shown := 0
	buckets.Iterate("e:", "e;", func(key string, value interface{}) bool { // ';' is the byte after ':'
		event := key[2:]
		line := "- [" + event + "](:e/" + event + ") · " + strconv.Itoa(value.(*bucket).count)
		if eventInfo(event) != nil {
			line += " · has a deadline"
		}
		res.Write(line + "\n")
		shown++
		return shown >= homeEvents // stop early so the page stays small
	})
	if events > homeEvents {
		res.Write("- … and " + strconv.Itoa(events-homeEvents) + " more. Open `:e/<event>` directly.\n")
	}
}

func renderReceipt(res *mux.ResponseWriter, req *mux.Request) {
	r := get(atoi(req.GetVar("id")))
	if r == nil {
		res.Write("# Receipt not found\n\n[Back](:)\n")
		return
	}
	res.Write("# Receipt #" + strconv.Itoa(r.ID) + "\n\n")
	res.Write("| | |\n|---|---|\n")
	res.Write("| Event | [" + r.Event + "](:e/" + r.Event + ") |\n")
	res.Write("| File | " + esc(r.Title) + " |\n")
	res.Write("| SHA-256 | `" + r.Hash + "` |\n")
	res.Write("| Recorded by | [" + r.Filer.String() + "](:a/" + r.Filer.String() + ") |\n")
	if r.Via != "" {
		res.Write("| Through realm | " + esc(r.Via) + " |\n")
	}
	res.Write("| Recorded at | block " + strconv.FormatInt(r.Height, 10) + " · " + stamp(r) + " |\n")
	writeDeadlineRows(res, r)
	if r.Note != "" {
		res.Write("| Note (self-declared) | " + esc(r.Note) + " |\n")
	}
	res.Write("\n**Is your file the same?** Run `shasum -a 256 <file>` and open `:v/" + strconv.Itoa(r.ID) + "/<hash>`.\n")
	res.Write("This receipt's own hash gives a match: [check](:v/" + strconv.Itoa(r.ID) + "/" + r.Hash + ").\n")
}

func renderVerify(res *mux.ResponseWriter, req *mux.Request) {
	id := atoi(req.GetVar("id"))
	given := strings.ToLower(req.GetVar("hash"))
	r := get(id)
	if r == nil {
		res.Write("# Receipt not found\n\n[Back](:)\n")
		return
	}
	if Verify(id, given) {
		res.Write("# ✅ Match\n\n")
		res.Write("This hash is exactly the one on [receipt #" + strconv.Itoa(id) + "](:r/" + strconv.Itoa(id) + ").\n\n")
	} else {
		res.Write("# ❌ No match\n\n")
		res.Write("[Receipt #" + strconv.Itoa(id) + "](:r/" + strconv.Itoa(id) + ") holds a different hash. ")
		res.Write("Even a one-byte change gives a completely different SHA-256.\n\n")
	}
	res.Write("| | |\n|---|---|\n")
	res.Write("| Your hash | `" + esc(given) + "` |\n")
	res.Write("| Receipt hash | `" + r.Hash + "` |\n")
	res.Write("| Recorded at | block " + strconv.FormatInt(r.Height, 10) + " · " + stamp(r) + " |\n")
	writeDeadlineRows(res, r)
}

// writeDeadlineRows adds the deadline verdict and who set the deadline.
func writeDeadlineRows(res *mux.ResponseWriter, r *Receipt) {
	ev := eventInfo(r.Event)
	if ev == nil {
		return
	}
	res.Write("| Deadline | " + verdict(r, ev) + " · closes " + ev.Deadline.Format("2006-01-02 15:04 UTC") + " |\n")
	res.Write("| Deadline set by | `" + ev.Opener.String() + "`, who opened the event. Not checked against the organizer. |\n")
}

func verdict(r *Receipt, ev *Event) string {
	if r.Time.After(ev.Deadline) {
		return "⏰ After close, " + late(r.Time.Unix()-ev.Deadline.Unix()) + " late"
	}
	return "✅ Before close"
}

// late writes a positive number of seconds as "3h 12m" or "2d 4h".
func late(sec int64) string {
	mins := sec / 60
	if sec%60 != 0 {
		mins++ // round up: one second late is still late
	}
	hours, mins := mins/60, mins%60
	days, hours := hours/24, hours%24
	if days > 0 {
		return strconv.FormatInt(days, 10) + "d " + strconv.FormatInt(hours, 10) + "h"
	}
	if hours > 0 {
		return strconv.FormatInt(hours, 10) + "h " + strconv.FormatInt(mins, 10) + "m"
	}
	return strconv.FormatInt(mins, 10) + "m"
}

func renderHash(res *mux.ResponseWriter, req *mux.Request) {
	hash := strings.ToLower(req.GetVar("hash"))
	res.Write("# Receipts for this hash\n\n`" + esc(hash) + "`\n\n")
	n := total(hashKey(hash))
	if n == 0 {
		res.Write("_No receipt carries this hash._ Check that you hashed the exact file, with `shasum -a 256`.\n")
		return
	}
	res.Write(strconv.Itoa(n) + " receipt(s), oldest first. The earliest block is the earliest public proof.\n\n")
	writePage(res, req, "h/"+hash, hashKey(hash), n, true)
}

func renderEvent(res *mux.ResponseWriter, req *mux.Request) {
	event := req.GetVar("event")
	res.Write("# Event: " + esc(event) + "\n\n")
	if ev := eventInfo(event); ev != nil {
		res.Write("**Opened by `" + ev.Opener.String() + "` at block " + strconv.FormatInt(ev.Height, 10) + ".** ")
		res.Write("Anyone can open an event name first, so check that the organizer published this address. ")
		res.Write("This page does not know who the organizer is.\n\n")
		res.Write("| | |\n|---|---|\n")
		res.Write("| Title | " + esc(ev.Title) + " |\n")
		if ev.Note != "" {
			res.Write("| Opener's note (self-declared) | " + esc(ev.Note) + " |\n")
		}
		res.Write("| Deadline | " + ev.Deadline.Format("2006-01-02 15:04 UTC") + ", block time. It can never be moved. |\n")
		res.Write("| Receipts | ✅ " + strconv.Itoa(ev.Before) + " before close · ⏰ " + strconv.Itoa(ev.After) + " after |\n\n")
	}
	n := total(eventKey(event))
	if n == 0 {
		res.Write("_No receipts for this event._\n")
		return
	}
	res.Write(strconv.Itoa(n) + " receipt(s), newest first.\n\n")
	writePage(res, req, "e/"+event, eventKey(event), n, false)
}

func renderFiler(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	res.Write("# Recorded by " + esc(addr) + "\n\n")
	n := total(filerKey(addr))
	if n == 0 {
		res.Write("_No receipts from this address._\n")
		return
	}
	res.Write(strconv.Itoa(n) + " receipt(s), newest first.\n\n")
	writePage(res, req, "a/"+addr, filerKey(addr), n, false)
}

// writePage shows one page of a list and links to its neighbours (?page=N, 1-based).
func writePage(res *mux.ResponseWriter, req *mux.Request, route, prefix string, n int, oldestFirst bool) {
	pageNo := atoi(req.Query.Get("page"))
	if pageNo < 1 {
		pageNo = 1
	}
	pages := (n + listLimit - 1) / listLimit
	if pageNo > pages {
		pageNo = pages
	}
	writeTable(res, page(prefix, (pageNo-1)*listLimit, listLimit, oldestFirst))
	if pages > 1 {
		res.Write("\nPage " + strconv.Itoa(pageNo) + " of " + strconv.Itoa(pages))
		if pageNo > 1 {
			res.Write(" · [previous](:" + route + "?page=" + strconv.Itoa(pageNo-1) + ")")
		}
		if pageNo < pages {
			res.Write(" · [next](:" + route + "?page=" + strconv.Itoa(pageNo+1) + ")")
		}
		res.Write("\n")
	}
}

func writeTable(res *mux.ResponseWriter, ids []int) {
	res.Write("| # | Event | File | SHA-256 | Block |\n|---|---|---|---|---|\n")
	for _, id := range ids {
		r := get(id)
		if r == nil {
			continue
		}
		n := strconv.Itoa(r.ID)
		res.Write("| [" + n + "](:r/" + n + ") | " + r.Event + " | " + esc(short(r.Title)) + " | `" + r.Hash[:12] + "…` | " + strconv.FormatInt(r.Height, 10) + mark(r) + " |\n")
	}
}

// mark flags a table row whose event has a deadline.
func mark(r *Receipt) string {
	switch statusOf(r) {
	case StatusBeforeClose:
		return " ✅"
	case StatusAfterClose:
		return " ⏰"
	}
	return ""
}

// short cuts a title for table rows; the full title is on the receipt page.
func short(s string) string {
	runes := []rune(s)
	if len(runes) <= titleShown {
		return s
	}
	return string(runes[:titleShown]) + "…"
}

func stamp(r *Receipt) string {
	return r.Time.UTC().Format("2006-01-02 15:04 UTC")
}

func atoi(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0
	}
	return n
}

// esc keeps filer-written text from turning into links, images, HTML or
// table breaks on the gnoweb page.
func esc(s string) string {
	var b strings.Builder
	for _, c := range s {
		switch c {
		case '\\', '`', '*', '_', '[', ']', '(', ')', '<', '>', '#', '|', '!', '~':
			b.WriteRune('\\')
		}
		b.WriteRune(c)
	}
	return b.String()
}
