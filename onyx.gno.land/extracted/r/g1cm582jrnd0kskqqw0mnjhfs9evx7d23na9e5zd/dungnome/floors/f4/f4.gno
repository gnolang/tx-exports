// Package f4 is the Dungnome floor pack for F4, The Herald's Bridge.
//
// It teaches composing realms: the player imports the dungeon core and calls
// its public Seal function, whose salt only the core knows.
package f4

import (
	"strconv"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Herald is what a solution implements.
type Herald interface {
	Announce(msg string) string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run checks that Announce(m) equals dungnome.Seal(m) for three seeded messages.
func (trial) Run(cur realm, hero string, solution any) string {
	hd, ok := solution.(Herald)
	if !ok {
		return "solution does not implement Herald"
	}
	s := floorkit.NewSeed(hero, "f4")
	for i := 0; i < 3; i++ {
		m := s.Word() + " " + s.Word()
		if got := hd.Announce(m); got != dungnome.Seal(m) {
			return "Announce(" + strconv.Quote(m) + ") = " + strconv.Quote(got) + ", want dungnome.Seal(...)"
		}
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f4", Act: 2, Order: 4, XP: 100, Format: floorkit.FormatTodo,
	Title:     "The Herald's Bridge",
	Concept:   "Import a realm and call its public functions",
	Interface: "Herald",
	Lore:      "A rope bridge over the abyss. The herald on the far side only trusts messages sealed by the dungeon itself.",
	Lesson: "Realms are composable: import another realm and call its public functions. " +
		"A function without `cur realm` is **non-crossing**: you call it like any Go function. " +
		"The dungeon exports `Seal(msg string) string`; its secret salt lives only in the dungeon's state, so you must call it, not copy it.",
	Iface: "type Herald interface {\n\tAnnounce(msg string) string\n}",
	Starter: `package f4

import "{{CORE}}"

type herald struct{}

// Announce must return dungnome.Seal(msg).
func (herald) Announce(msg string) string {
	return "" // TODO: one line
}

func Submit(cur realm) string {
	return dungnome.Submit(cross(cur), "f4", herald{})
}`,
	Hint: "Seal is non-crossing, so no `cross(cur)` is needed: `dungnome.Seal(msg)`.",
	Badge: []string{
		"..........",
		"..ssssss..",
		".ss....ss.",
		"ss......ss",
		"ssssssssss",
		"s.aa..aa.s",
		"aaaaaaaaaa",
		"aaaaaaaaaa",
	},
}
