package receipts

import (
	"strconv"
	"strings"

	"gno.land/p/nt/mux/v0"
)

const (
	homeLatest = 10 // receipts on the home page
	listLimit  = 30 // receipts on an event / address / hash page
	homeEvents = 20 // events listed on the home page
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
	res.Write("Receipts: **" + strconv.Itoa(len(all)) + "** · events: **" + strconv.Itoa(byEvent.Size()) + "**\n\n")

	if len(all) == 0 {
		res.Write("_No receipts yet._\n")
		return
	}
	res.Write("## Latest\n\n")
	writeTable(res, latest(homeLatest))

	res.Write("\n## Events\n\n")
	shown := 0
	byEvent.Iterate("", "", func(key string, value interface{}) bool {
		res.Write("- [" + key + "](:e/" + key + ") · " + strconv.Itoa(len(value.([]int))) + "\n")
		shown++
		return shown >= homeEvents // stop early so the page stays small
	})
	if byEvent.Size() > homeEvents {
		res.Write("- … and " + strconv.Itoa(byEvent.Size()-homeEvents) + " more. Open `:e/<event>` directly.\n")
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
}

func renderHash(res *mux.ResponseWriter, req *mux.Request) {
	hash := strings.ToLower(req.GetVar("hash"))
	ids := indexOf(&byHash, hash)
	res.Write("# Receipts for this hash\n\n`" + esc(hash) + "`\n\n")
	if len(ids) == 0 {
		res.Write("_No receipt carries this hash._ Check that you hashed the exact file, with `shasum -a 256`.\n")
		return
	}
	res.Write(strconv.Itoa(len(ids)) + " receipt(s), oldest first. The earliest block is the earliest public proof.\n\n")
	writeTable(res, pick(ids, true))
}

func renderEvent(res *mux.ResponseWriter, req *mux.Request) {
	event := req.GetVar("event")
	ids := indexOf(&byEvent, event)
	res.Write("# Event: " + esc(event) + "\n\n")
	if len(ids) == 0 {
		res.Write("_No receipts for this event._\n")
		return
	}
	res.Write(strconv.Itoa(len(ids)) + " receipt(s), newest first.\n\n")
	writeTable(res, pick(ids, false))
}

func renderFiler(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	ids := indexOf(&byFiler, addr)
	res.Write("# Recorded by " + esc(addr) + "\n\n")
	if len(ids) == 0 {
		res.Write("_No receipts from this address._\n")
		return
	}
	res.Write(strconv.Itoa(len(ids)) + " receipt(s), newest first.\n\n")
	writeTable(res, pick(ids, false))
}

func writeTable(res *mux.ResponseWriter, rs []*Receipt) {
	res.Write("| # | Event | File | SHA-256 | Block |\n|---|---|---|---|---|\n")
	for _, r := range rs {
		id := strconv.Itoa(r.ID)
		res.Write("| [" + id + "](:r/" + id + ") | " + r.Event + " | " + esc(r.Title) + " | `" + r.Hash[:12] + "…` | " + strconv.FormatInt(r.Height, 10) + " |\n")
	}
}

// latest returns up to n receipts, newest first.
func latest(n int) []*Receipt {
	out := []*Receipt{}
	for i := len(all) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, all[i])
	}
	return out
}

// pick turns ids into receipts, capped at listLimit.
// oldestFirst keeps index order; otherwise newest comes first.
func pick(ids []int, oldestFirst bool) []*Receipt {
	out := []*Receipt{}
	for i := 0; i < len(ids) && len(out) < listLimit; i++ {
		j := i
		if !oldestFirst {
			j = len(ids) - 1 - i
		}
		out = append(out, get(ids[j]))
	}
	return out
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
