// Package perks is a supporters' corner for any Noren page, and the worked
// example of Noren's supporter-perks reads (PRD F25): any realm can import
// the hub and ask, from chain state alone, whether a wallet supports a page,
// how much, and how many pages it supports. No Noren server is involved.
//
// A wallet the hub records as a page's supporter can leave one note in that
// page's corner; a new note replaces its old one, so a corner holds at most
// one note per supporter, and supporters cost real tips. Each note shows the
// supporter's tier when they wrote it, read from the hub then; a supporter's
// own view (fan/<address>) reads it live. The page's owner can take any note
// in their corner down (perks/v7, audit PAGE-11).
package perks

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nym-noren001/noren/v3"
	hub "gno.land/r/nym-noren001/hub/v6"
)

// NoteMax is the longest note, in characters.
const NoteMax = 140

// Tier thresholds, in ugnot given to the page in all.
const (
	RegularUgnot = 1_000_000  // 1 GNOT
	PatronUgnot  = 10_000_000 // 10 GNOT
)

type note struct {
	text string // checked, raw; escaped when rendered
	at   int64  // block height
	// The writer's tier when the note was written. Kept with the note so a view
	// of the corner reads no hub records (audit PAGE-12): each hub lookup can
	// cross several hub versions.
	tier string
}

// notes: "<page>/<fan>" -> *note, every page's corner in one tree, so the
// first note on a page costs only its own entry (v2 gave each page its own
// tree, which locked about 11 KB, 1.15 GNOT, from that first supporter).
// counts: page -> number of notes in its corner.
var (
	notes  = bptree.NewBPTree32()
	counts = bptree.NewBPTree32()
)

func noteKey(page, fan string) string { return page + "/" + fan }

func addCount(page string, delta int) {
	n := Notes(page) + delta
	if n <= 0 {
		counts.Remove(page)
		return
	}
	counts.Set(page, n)
}

func callerOf(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	return rlm.Previous().Address()
}

func refuseCoins(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("invalid realm")
	}
	if rlm.Previous().IsUserCall() && len(unsafe.OriginSend()) != 0 {
		panic("this action takes no coins; send it again without any")
	}
}

// Post leaves (or replaces) the caller's note in a page's corner. Only a
// wallet the Noren hub records as one of the page's supporters may post.
func Post(cur realm, page address, text string) {
	refuseCoins(0, cur)
	fan := callerOf(0, cur)
	if !page.IsValid() {
		panic("not a page address")
	}
	if !hub.IsSupporter(page.String(), fan.String()) {
		panic("only this page's supporters can post here: tip the page on Noren first")
	}
	text = strings.TrimSpace(text)
	if text == "" {
		panic("write a note first")
	}
	if err := noren.CheckLine(text, NoteMax); err != nil {
		panic("note: " + err.Error())
	}
	if !notes.Set(noteKey(page.String(), fan.String()), &note{text: text, at: runtime.ChainHeight(), tier: Tier(page.String(), fan.String())}) {
		addCount(page.String(), 1)
	}
	chain.Emit("CornerNote", "page", page.String(), "fan", fan.String())
}

// Remove takes the caller's own note down.
func Remove(cur realm, page address) {
	refuseCoins(0, cur)
	fan := callerOf(0, cur)
	if _, removed := notes.Remove(noteKey(page.String(), fan.String())); !removed {
		panic("you have no note here")
	}
	addCount(page.String(), -1)
	chain.Emit("CornerNoteRemoved", "page", page.String(), "fan", fan.String())
}

// Hide takes a supporter's note down from the caller's own corner: a page's
// owner decides what stays under their page, including notes from wallets that
// no longer support it.
func Hide(cur realm, fan address) {
	refuseCoins(0, cur)
	page := callerOf(0, cur)
	if _, removed := notes.Remove(noteKey(page.String(), fan.String())); !removed {
		panic("that wallet has no note in your corner")
	}
	addCount(page.String(), -1)
	chain.Emit("CornerNoteHidden", "page", page.String(), "fan", fan.String())
}

// Tier is a supporter's standing with a page, from the hub's own record:
// "" (not a supporter), "supporter", "regular" (1 GNOT or 3 payments) or
// "patron" (10 GNOT). Other realms can import and use it as is.
func Tier(page, fan string) string {
	count, total, _ := hub.Support(page, fan)
	switch {
	case count == 0:
		return ""
	case total >= PatronUgnot:
		return "patron"
	case total >= RegularUgnot || count >= 3:
		return "regular"
	default:
		return "supporter"
	}
}

// Notes is how many notes a page's corner holds.
func Notes(page string) int {
	if v := counts.Get(page); v != nil {
		return v.(int)
	}
	return 0
}

var badge = map[string]string{"supporter": "🌱 supporter", "regular": "🌸 regular", "patron": "🏮 patron"}

// NotesPerView is how many notes one view of a corner shows; the rest are
// reached with the next-page link, so a render costs the same however many
// supporters post.
const NotesPerView = 30

// Render shows how to use the corner (""), a page's corner ("<page>", and
// "<page>/after/<fan>" for the notes after that supporter's), or one
// supporter's standing ("<page>/fan/<fan>").
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if parts[0] == "" {
		return intro()
	}
	page := address(parts[0])
	if !page.IsValid() {
		return "# Not a page\n\nOpen a corner at `:` followed by a page's g1 address."
	}
	switch {
	case len(parts) == 1:
		return renderCorner(page.String(), "")
	case len(parts) == 3 && parts[1] == "fan":
		return renderFan(page.String(), parts[2])
	case len(parts) == 3 && parts[1] == "after" && address(parts[2]).IsValid():
		return renderCorner(page.String(), parts[2])
	}
	return "# Not a page of notes"
}

// renderCorner shows up to NotesPerView notes of a page's corner, starting
// after the supporter named by after ("" for the first). It reads only the
// notes it shows plus one, so a view costs the same however many there are.
func renderCorner(page, after string) string {
	var b strings.Builder
	b.WriteString("# Supporters' corner\n\n")
	b.WriteString("For the Noren page of [" + page + "](/u/" + page + "). ")
	b.WriteString("Only its supporters can post here: the realm asks the Noren hub on chain.\n\n")
	if Notes(page) == 0 {
		b.WriteString("_No notes yet._\n")
		return b.String()
	}
	// Keys are "<page>/<fan>"; "0" follows "/" in byte order, so it ends the range.
	start := noteKey(page, "")
	if after != "" {
		start = noteKey(page, after) + "\x00"
	}
	shown, last, more := 0, "", false
	notes.Iterate(start, page+"0", func(key string, v any) bool {
		if shown == NotesPerView {
			more = true
			return true
		}
		fan := key[len(page)+1:]
		n := v.(*note)
		label := badge[n.tier]
		if label == "" {
			label = "supporter"
		}
		b.WriteString("> " + noren.Text(n.text) + "\n>\n")
		b.WriteString("> — [" + shortAddr(fan) + "](:" + page + "/fan/" + fan + ") · " + label + " · block " + strconv.FormatInt(n.at, 10) + "\n\n")
		shown++
		last = fan
		return false
	})
	if more {
		b.WriteString("[Next " + strconv.Itoa(NotesPerView) + " notes →](:" + page + "/after/" + last + ")\n")
	}
	return b.String()
}

// renderFan shows one supporter's standing with a page, and how many pages
// they support (hub.SupportedPages), read once for this one wallet.
func renderFan(page, fan string) string {
	if !address(fan).IsValid() {
		return "# Not a wallet"
	}
	count, total, first := hub.Support(page, fan)
	if count == 0 {
		return "# Not a supporter\n\nThis wallet has not supported [this page](/u/" + page + ") yet."
	}
	seals := len(hub.SupportedPages(fan))
	pages := " Noren pages"
	if seals == 1 {
		pages = " Noren page"
	}
	return "# " + shortAddr(fan) + "\n\n" +
		badge[Tier(page, fan)] + " of [this page](/u/" + page + ")\n\n" +
		"- payments: " + strconv.Itoa(count) + "\n" +
		"- given in all: " + gnot(total) + " GNOT\n" +
		"- supporter since block " + strconv.FormatInt(first, 10) + "\n" +
		"- supports " + strconv.Itoa(seals) + pages + "\n\n" +
		"[Back to the corner](:" + page + ")\n"
}

// gnot formats ugnot as GNOT with up to six decimals: 2500000 -> "2.5".
func gnot(ugnot int64) string {
	whole, frac := ugnot/1_000_000, ugnot%1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0")
}

func shortAddr(a string) string {
	if len(a) < 14 {
		return a
	}
	return a[:8] + "…" + a[len(a)-4:]
}

func intro() string {
	return "# Supporters' corner\n\n" +
		"A small realm that gives the supporters of any Noren page a perk: one note in the page's corner. " +
		"It is the worked example of the Noren hub's supporter reads, which any realm can import:\n\n" +
		"```go\nimport hub \"gno.land/r/nym-noren001/hub/v6\"\n\n" +
		"hub.IsSupporter(page, fan string) bool\n" +
		"hub.Support(page, fan string) (count int, totalUgnot int64, firstHeight int64)\n" +
		"hub.SupportedPages(fan string) []string\n```\n\n" +
		"Open a corner at `:` followed by a page's g1 address. To post, call `Post(page, text)` from a wallet that has tipped the page.\n"
}
