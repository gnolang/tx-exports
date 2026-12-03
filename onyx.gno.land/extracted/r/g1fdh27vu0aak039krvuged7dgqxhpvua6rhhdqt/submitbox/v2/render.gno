package submitbox

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/mux/v0"
)

const (
	listLimit  = 20 // submissions shown on an event page
	homeEvents = 10
	titleShown = 40
)

var (
	router *mux.Router
	// base and receiptsBase are absolute gnoweb paths: gnoweb renders a link
	// that starts with ':' as dead text.
	base, receiptsBase string
)

func init() {
	base = "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
	receiptsBase = "/" + strings.TrimPrefix(receiptsPath, "gno.land/")
	router = mux.NewRouter()
	router.HandleFunc("", renderHome)
	router.HandleFunc("e/{event}", renderEvent)
}

// Render is what gnoweb shows at .../submitbox/v2:<path>.
func Render(path string) string {
	return router.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	res.Write("# Submission box\n\n")
	res.Write("A hackathon inbox built on [Receipt Tavern](" + receiptsBase + "). ")
	res.Write("It takes your receipt only if it was recorded **before the event's deadline**. ")
	res.Write("It does not decide that itself: it asks the receipts realm with `Status(id)`.\n\n")
	res.Write("- Only the address that recorded a receipt can submit it.\n")
	res.Write("- Submitting again replaces your earlier submission. The latest one counts.\n")
	res.Write("- The box keeps the receipt number, never the file.\n\n")
	if events == 0 {
		res.Write("_No submissions yet._\n")
		return
	}
	res.Write("## Events\n\n")
	shown := 0
	boxes.Iterate("", "", func(key string, value interface{}) bool {
		res.Write("- [" + key + "](" + base + ":e/" + key + ") · " + strconv.Itoa(value.(*avl.Tree).Size()) + " submission(s)\n")
		shown++
		return shown >= homeEvents
	})
	if events > shown {
		res.Write("- … and " + strconv.Itoa(events-shown) + " more.\n")
	}
}

func renderEvent(res *mux.ResponseWriter, req *mux.Request) {
	event := req.GetVar("event")
	res.Write("# Submissions: " + esc(event) + "\n\n")
	box, ok := boxes.Get(event).(*avl.Tree)
	if !ok || box.Size() == 0 {
		res.Write("_No submissions for this event._\n")
		return
	}
	res.Write("Every receipt here was recorded before the deadline of [" + esc(event) + "](" + receiptsBase + ":e/" + event + ").\n\n")
	// One line per entry, not a table: on a phone the table header broke as "Rec/eipt".
	shown := 0
	box.Iterate("", "", func(_ string, value interface{}) bool {
		e := value.(*Entry)
		n := strconv.Itoa(e.ReceiptID)
		line := "- **[#" + n + "](" + receiptsBase + ":r/" + n + ")** ✅ before close · block " + strconv.FormatInt(e.Height, 10) + " · " + esc(short(e.Title))
		if e.Replaced != 0 {
			line += " (replaces #" + strconv.Itoa(e.Replaced) + ")"
		}
		res.Write(line + "\n")
		shown++
		return shown >= listLimit
	})
	if box.Size() > shown {
		res.Write("\n… and " + strconv.Itoa(box.Size()-shown) + " more.\n")
	}
}

func short(s string) string {
	runes := []rune(s)
	if len(runes) <= titleShown {
		return s
	}
	return string(runes[:titleShown]) + "…"
}

// esc keeps filer-written text from turning into links, HTML or table breaks.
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
