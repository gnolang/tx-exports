// Package p2 is the Dungnome floor pack for P2, The Guestbook: the guided
// project that closes Act II.
//
// The player builds a small but complete realm: a guestbook that stores one
// signed message per caller in an avl.Tree, refuses bad messages and renders
// itself for gnoweb. It combines everything from F1 to F4.
package p2

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p2/visitor"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

const maxLen = 140

// Guestbook is what a solution implements.
type Guestbook interface {
	Sign(cur realm, msg string) error
	Count() int
	Page(path string) string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run signs the book as this pack and as the visitor realm, then checks the
// count, the refusals and the rendered page. Counts are compared with the
// count before the trial, so the book does not have to be empty.
func (trial) Run(cur realm, hero string, solution any) string {
	b, ok := solution.(Guestbook)
	if !ok {
		return "solution does not implement Guestbook"
	}
	me := cur.Address().String()
	guest := chain.PackageAddress(visitorPath).String()
	s := floorkit.NewSeed(hero, "p2")
	first, second, theirs := s.Word()+" "+s.Word(), s.Word()+" "+s.Word(), s.Word()+" "+s.Word()
	before := b.Count()

	if err := b.Sign(cross(cur), first); err != nil {
		return "step 2: Sign(" + strconv.Quote(first) + ") failed: " + err.Error()
	}
	if b.Count() != before+1 {
		return "step 1: after one signature Count() is " + strconv.Itoa(b.Count()) + ", want " + strconv.Itoa(before+1)
	}
	if err := visitor.Sign(cross(cur), b, theirs); err != nil {
		return "step 2: a second visitor could not sign: " + err.Error()
	}
	if b.Count() != before+2 {
		return "step 2: two different callers signed, but Count() is " + strconv.Itoa(b.Count()) + ", want " + strconv.Itoa(before+2) +
			". Key the entries by cur.Previous().Address()"
	}
	if err := b.Sign(cross(cur), second); err != nil {
		return "step 2: signing again failed: " + err.Error()
	}
	if b.Count() != before+2 {
		return "step 2: signing again must replace your entry, not add one"
	}

	for _, bad := range []string{"", "   ", strings.Repeat("x", maxLen+1)} {
		if err := b.Sign(cross(cur), bad); err == nil {
			return "step 3: Sign(" + strconv.Quote(short(bad)) + ") must return an error"
		}
	}

	lines := strings.Split(b.Page(""), "\n")
	if lines[0] != "# Guestbook" {
		return "step 4: the first line of Page(\"\") must be \"# Guestbook\", got " + strconv.Quote(lines[0])
	}
	for _, want := range []string{"- " + me + ": " + second, "- " + guest + ": " + theirs} {
		if !hasLine(lines, want) {
			return "step 4: Page(\"\") has no line " + strconv.Quote(want)
		}
	}
	return ""
}

const visitorPath = "gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/p2/visitor"

func hasLine(lines []string, want string) bool {
	for _, l := range lines {
		if l == want {
			return true
		}
	}
	return false
}

func short(s string) string {
	if len(s) > 12 {
		return s[:12] + "..."
	}
	return s
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "p2", Act: 2, Order: 9, XP: 250, Format: floorkit.FormatProject,
	Title:     "The Guestbook",
	Concept:   "Guided project: a complete realm with state, callers and a page",
	Interface: "Guestbook",
	Lore:      "At the end of the Inner Halls lies an empty book on a stone lectern. Every hero who passes is expected to leave a line in it.",
	Lesson: "Time to build a whole realm on your own: a guestbook. Visitors sign it from their wallet or from another realm, " +
		"each visitor has one entry, and gnoweb shows the book through `Render`. It uses everything from Act II: " +
		"crossing functions (F1), Markdown pages (F2), `avl.Tree` state (F3) and calling other realms (F4).",
	Iface: "type Guestbook interface {\n\tSign(cur realm, msg string) error\n\tCount() int\n\tPage(path string) string\n}",
	Starter: `package guestbook

import (
	"chain"
	"errors"
	"strings"

	"gno.land/p/nt/avl/v0"
	"{{CORE}}"
)

type book struct {
	entries *avl.Tree // address -> message
}

// Step 1: count the entries.
func (b *book) Count() int {
	return 0 // TODO
}

// Steps 2 and 3: store msg for the caller, refuse bad messages.
func (b *book) Sign(cur realm, msg string) error {
	// TODO step 3: refuse empty messages and messages over 140 bytes
	// TODO step 2: who := ...; store msg under who
	_ = errors.New
	_ = strings.TrimSpace
	return nil
}

// Step 4: "# Guestbook", then "- <address>: <message>" per entry.
func (b *book) Page(path string) string {
	out := "" // TODO
	return out
}

var guestbook = &book{entries: avl.NewTree()}

// Sign lets wallets sign too: gnokey maketx call -func Sign -args "hello"
func Sign(cur realm, msg string) error { return guestbook.Sign(cross(cur), msg) }

func Render(path string) string { return guestbook.Page(path) }

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "p2", guestbook)
}`,
	Hint: "A wallet that calls `Sign` and a realm that calls `guestbook.Sign` are both `cur.Previous()` inside the method.",
	Steps: []floorkit.Step{
		{
			Title:  "Store the entries",
			Lesson: "Keep one entry per visitor in the `avl.Tree`, with the visitor's address as the key. `Count` returns how many visitors signed.",
			Hint:   "`b.entries.Size()`",
		},
		{
			Title: "Sign as the caller",
			Lesson: "`Sign` is a crossing method: inside it, `cur.Previous().Address()` is whoever called it, a wallet or another realm. " +
				"Store the message under that address. Signing again replaces the old message, so `Count` does not grow.",
			Hint: "`b.entries.Set(who.String(), msg)` both adds and replaces.",
		},
		{
			Title: "Refuse bad messages",
			Lesson: "Return an error, and store nothing, when the message is empty or only spaces, or longer than 140 bytes. " +
				"Returning an error instead of panicking lets the caller decide what to do.",
			Hint: "`strings.TrimSpace(msg) == \"\"` and `len(msg) > 140`.",
		},
		{
			Title: "Render the book",
			Lesson: "`Page(path)` returns Markdown: the first line is `# Guestbook`, then one line per entry: `- <address>: <message>`. " +
				"`Render` calls it, so your guestbook shows up in gnoweb. Escape nothing for now; the trial uses plain words.",
			Hint: "`b.entries.Iterate(\"\", \"\", func(k string, v any) bool { ...; return false })` walks the entries in key order.",
		},
	},
	Badge: []string{
		"pppppppppp",
		"pyyyypyyyp",
		"pykkypykyp",
		"pyyyypyyyp",
		"pykyypykkp",
		"pyyyypyyyp",
		"pppppppppp",
		"....nn....",
	},
}
