// Package f1 is the Dungnome floor pack for F1, The Greeting Hall.
//
// It teaches deploying a realm and crossing into another realm. The player's
// Greet method is called with names picked from a seed, so hard-coded answers
// fail.
package f1

import (
	"strconv"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Greeter is what a solution implements. Gno interfaces are structural: the
// player's type only needs the same method, no import of this type.
type Greeter interface {
	Greet(name string) string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run calls Greet with five seeded names.
func (trial) Run(cur realm, hero string, solution any) string {
	g, ok := solution.(Greeter)
	if !ok {
		return "solution does not implement Greeter"
	}
	s := floorkit.NewSeed(hero, "f1")
	for i := 0; i < 5; i++ {
		n := s.Name()
		if got := g.Greet(n); got != "Hello, "+n+"!" {
			return "Greet(" + strconv.Quote(n) + ") = " + strconv.Quote(got) + ", want " + strconv.Quote("Hello, "+n+"!")
		}
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f1", Act: 2, Order: 1, XP: 100, Format: floorkit.FormatTodo,
	Title:     "The Greeting Hall",
	Concept:   "Deploy a realm and cross into another realm",
	Interface: "Greeter",
	Lore:      "A torch-lit hall. A stone gnome blocks the stairs and will only let you pass if you greet travellers properly.",
	Lesson: "Every realm is deployed under your own namespace `gno.land/r/<your-address>/...`. " +
		"A function whose first parameter is `cur realm` is a **crossing function**; you call one in another realm with `cross(cur)`. " +
		"The dungeon then calls *your* `Greet` with names it picks from a seed, so hard-coded answers fail.",
	Iface: "type Greeter interface {\n\tGreet(name string) string\n}",
	Starter: `package f1

import "{{CORE}}"

type greeter struct{}

// Greet must return exactly "Hello, <name>!".
func (greeter) Greet(name string) string {
	return "" // TODO: build the greeting
}

// Submit is the function you call from your wallet. cur is your realm;
// cross(cur) hands control to the dungeon, which then tests your greeter.
func Submit(cur realm) string {
	return dungnome.Submit(/* TODO: cross into the dungeon */, "f1", greeter{})
}`,
	Hint: "Mind the comma, the space and the exclamation mark. The first argument of Submit is `cross(cur)`.",
	Badge: []string{
		".xxxxxxxx.",
		"xwwwwwwwwx",
		"xwkwwkwwkx",
		"xwwwwwwwwx",
		".xxxxxxxx.",
		"..xx......",
		".xx.......",
		"xx........",
	},
}
