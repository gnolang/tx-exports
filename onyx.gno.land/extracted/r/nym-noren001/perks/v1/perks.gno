// Package perks is a supporters' corner for any Noren page, and the worked
// example of Noren's supporter-perks reads (PRD F25): any realm can import
// the hub and ask, from chain state alone, whether a wallet supports a page,
// how much, and how many pages it supports. No Noren server is involved.
//
// A wallet the hub records as a page's supporter can leave one note in that
// page's corner; a new note replaces its old one, so a corner holds at most
// one note per supporter, and supporters cost real tips. Each note shows the
// supporter's tier, read live from the hub.
package perks

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nym-noren001/noren/v0"
	hub "gno.land/r/nym-noren001/hub/v2"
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
}

// corners: page address -> *bptree.BPTree (fan address -> *note).
var corners = bptree.NewBPTree32()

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
	c := corner(page.String(), true)
	c.Set(fan.String(), &note{text: text, at: runtime.ChainHeight()})
	chain.Emit("CornerNote", "page", page.String(), "fan", fan.String())
}

// Remove takes the caller's own note down.
func Remove(cur realm, page address) {
	refuseCoins(0, cur)
	fan := callerOf(0, cur)
	c := corner(page.String(), false)
	if c == nil || !c.Has(fan.String()) {
		panic("you have no note here")
	}
	c.Remove(fan.String())
	chain.Emit("CornerNoteRemoved", "page", page.String(), "fan", fan.String())
}

func corner(page string, create bool) *bptree.BPTree {
	if v := corners.Get(page); v != nil {
		return v.(*bptree.BPTree)
	}
	if !create {
		return nil
	}
	t := bptree.NewBPTree32()
	corners.Set(page, t)
	return t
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
	c := corner(page, false)
	if c == nil {
		return 0
	}
	return c.Size()
}

var badge = map[string]string{"supporter": "🌱 supporter", "regular": "🌸 regular", "patron": "🏮 patron"}

// NotesPerView is how many notes one view of a corner shows; the rest are
// reached with the next-page link, so a render costs the same however many
// supporters post.
const NotesPerView = 30

// Render shows how to use the corner (""), a page's corner ("<page>" or
// "<page>/<offset>"), or one supporter's standing ("<page>/fan/<fan>").
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if parts[0] == "" {
		return intro()
	}
	page := address(parts[0])
	if !page.IsValid() {
		return "# Not a page\n\nOpen a corner at `:` followed by a page's g1 address."
	}
	if len(parts) == 3 && parts[1] == "fan" {
		return renderFan(page.String(), parts[2])
	}
	offset := 0
	if len(parts) == 2 {
		n, err := strconv.Atoi(parts[1])
		if err != nil || n < 0 {
			return "# Not a page of notes"
		}
		offset = n
	}
	return renderCorner(page.String(), offset)
}

func renderCorner(page string, offset int) string {
	var b strings.Builder
	b.WriteString("# Supporters' corner\n\n")
	b.WriteString("For the Noren page of [" + page + "](/u/" + page + "). ")
	b.WriteString("Only its supporters can post here: the realm asks the Noren hub on chain.\n\n")
	c := corner(page, false)
	if c == nil || c.Size() == 0 {
		b.WriteString("_No notes yet._\n")
		return b.String()
	}
	c.IterateByOffset(offset, NotesPerView, func(fan string, v any) bool {
		n := v.(*note)
		label := badge[Tier(page, fan)]
		if label == "" {
			label = "former supporter"
		}
		b.WriteString("> " + noren.Text(n.text) + "\n>\n")
		b.WriteString("> — [" + shortAddr(fan) + "](:" + page + "/fan/" + fan + ") · " + label + " · block " + strconv.FormatInt(n.at, 10) + "\n\n")
		return false
	})
	if next := offset + NotesPerView; next < c.Size() {
		b.WriteString("[Next " + strconv.Itoa(NotesPerView) + " notes →](:" + page + "/" + strconv.Itoa(next) + ")\n")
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
		"```go\nimport hub \"gno.land/r/nym-noren001/hub/v2\"\n\n" +
		"hub.IsSupporter(page, fan string) bool\n" +
		"hub.Support(page, fan string) (count int, totalUgnot int64, firstHeight int64)\n" +
		"hub.SupportedPages(fan string) []string\n```\n\n" +
		"Open a corner at `:` followed by a page's g1 address. To post, call `Post(page, text)` from a wallet that has tipped the page.\n"
}
