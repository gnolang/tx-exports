// Package f7 is the Dungnome floor pack for F7, The Keeper's Seal.
//
// It teaches access control: a method that changes state must check that
// cur.Previous() is the owner. The player's keeper is owned by this pack; the
// checker first changes the motto as the owner, then asks a second realm (the
// intruder) to try. The starter forgets the check.
package f7

import (
	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f7/intruder"
	"gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/v2"
)

// Keeper is what a solution implements.
type Keeper interface {
	SetMotto(cur realm, motto string) error
	Motto() string
}

type trial struct{}

func (trial) Info() floorkit.Info { return info }

// Run: the owner (this pack) must be able to set the motto, the intruder
// realm must not.
func (trial) Run(cur realm, hero string, solution any) string {
	k, ok := solution.(Keeper)
	if !ok {
		return "solution does not implement Keeper"
	}
	motto := "motto of " + floorkit.NewSeed(hero, "f7").Name()
	if err := k.SetMotto(cross(cur), motto); err != nil {
		return "the owner (" + cur.Address().String() + ") could not set the motto: " + err.Error()
	}
	if k.Motto() != motto {
		return "SetMotto by the owner returned no error, but the motto did not change"
	}
	if err := intruder.Try(cross(cur), k); err == nil {
		return "an intruder realm changed the motto: compare cur.Previous().Address() with the owner"
	}
	if k.Motto() != motto {
		return "SetMotto returned an error for the intruder, but the motto changed anyway"
	}
	return ""
}

func init(cur realm) {
	dungnome.RegisterFloor(cross(cur), trial{})
}

var info = floorkit.Info{
	ID: "f7", Act: 3, Order: 3, XP: 150, Format: floorkit.FormatFix,
	Title:     "The Keeper's Seal",
	Concept:   "Access control: only the owner may change state",
	Interface: "Keeper",
	Lore:      "The keeper guards the tower's motto. Anyone who whispers to it can rewrite it, and the motto changes every night.",
	Lesson: "Public functions can be called by anyone: every wallet and every realm. A function that changes state must check who is calling, " +
		"with `cur.Previous().Address()`, and refuse everyone but the owner. Realms have addresses too: " +
		"`chain.PackageAddress(path)` gives the address of the realm at path. Return an error instead of panicking when you refuse, so the caller can handle it.",
	Iface: "type Keeper interface {\n\tSetMotto(cur realm, motto string) error\n\tMotto() string\n}",
	Starter: `package f7

import (
	"chain"

	"{{CORE}}"
)

// keeper guards a motto that only its owner may change.
type keeper struct {
	owner address
	motto string
}

func (k *keeper) Motto() string { return k.motto }

// SetMotto changes the motto. Only the owner may do this.
func (k *keeper) SetMotto(cur realm, motto string) error {
	k.motto = motto
	return nil
}

func Submit(cur realm) string {
	// The keeper is owned by the floor pack that tests it.
	owner := chain.PackageAddress("gno.land/r/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floors/f7")
	return dungnome.Submit(cross(cur), "f7", &keeper{owner: owner, motto: "silence"})
}`,
	Hint: "Return `errors.New(...)` when `cur.Previous().Address()` is not `k.owner` (add the `errors` import).",
	Badge: []string{
		"...gggg...",
		"..gg..gg..",
		"..gg..gg..",
		"...gggg...",
		"....gg....",
		"....gggg..",
		"....gg....",
		"....ggg...",
	},
}
