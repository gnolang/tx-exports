// Package f2 is the Dungnome floor pack for F2, The Render Shrine.
//
// It teaches building Markdown for gnoweb: a "# " heading followed by "- "
// list items, in order.
package f2

import (
	"strconv"
	"strings"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Shrine is what a solution implements.
type Shrine interface {
	Page(title string, items []string) string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run asks for a page with a seeded title and 1-5 seeded items.
func (trial) Run(cur realm, hero string, solution any) string {
	sh, ok := solution.(Shrine)
	if !ok {
		return "solution does not implement Shrine"
	}
	s := floorkit.NewSeed(hero, "f2")
	title := s.Name()
	want := make([]string, 1+s.Intn(5))
	for i := range want {
		want[i] = s.Word()
	}
	// Hand over a copy so the player's code cannot change our expected list.
	given := make([]string, len(want))
	copy(given, want)

	lines := strings.Split(sh.Page(title, given), "\n")
	if lines[0] != "# "+title {
		return "first line must be " + strconv.Quote("# "+title) + ", got " + strconv.Quote(lines[0])
	}
	j := 0
	for _, ln := range lines[1:] {
		if j < len(want) && ln == "- "+want[j] {
			j++
		}
	}
	if j != len(want) {
		return "missing or out-of-order list item " + strconv.Quote("- "+want[j])
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f2", Act: 2, Order: 2, XP: 100, Format: floorkit.FormatTodo,
	Title:     "The Render Shrine",
	Concept:   "Build Markdown pages for gnoweb",
	Interface: "Shrine",
	Lore:      "Murals cover the shrine walls, but they are blank. The shrine wants a page it can display.",
	Lesson: "`Render(path string) string` returns Markdown that gnoweb turns into a page. " +
		"Here you practise building Markdown as a string: a `# ` heading and `- ` list items, in order.",
	Iface: "type Shrine interface {\n\tPage(title string, items []string) string\n}",
	Starter: `package f2

import "{{CORE}}"

type shrine struct{}

// Page: the first line is "# <title>", then each item as "- <item>", in order.
func (shrine) Page(title string, items []string) string {
	out := "" // TODO: start with the heading line
	for _, it := range items {
		_ = it // TODO: add one list line per item
	}
	return out
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f2", shrine{})
}`,
	Hint: "Separate lines with \"\\n\". Extra blank lines are fine.",
	Badge: []string{
		"pppppppppp",
		"pyyyyyyyyp",
		".ykkkkkky.",
		".yyyyyyyy.",
		".ykkkkyyy.",
		".yyyyyyyy.",
		"pyyyyyyyyp",
		"pppppppppp",
	},
}
