// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the world refuses in a wing, with the exact words: a portal from a
// wing its owner has not opened, a second portal from one builder, a
// portal into a room the builder does not own, a thirteenth exit, and
// closing someone else's portal. And what the wing's own code answers for
// words that are not portals.
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/fixtures/attic/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1"
	_ "gno.land/r/nym-warren001/fixtures/nook/v1"
	_ "gno.land/r/nym-warren001/rooms/eastwing/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	owner   = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the wing's owner under gno test, and bare's
	dana    = address("g1v3skuc2lta047h6lta047h6lta047h6lf39m4h") // kittest.Addr("dana"), nook's owner
	erin    = address("g1v4exjmjlta047h6lta047h6lta047h6lv8sj8d") // kittest.Addr("erin"), attic's owner
	carol   = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94") // kittest.Addr("carol"), a player
	mallory = address("g1d4skcmr0wfu47h6lta047h6lta047h6lz9cwc9") // kittest.Addr("mallory"), owns no room
)

func try(f func()) string {
	switch v := revive(f).(type) {
	case nil:
		return "ok"
	case string:
		return v
	}
	return "panic"
}

func dig(cur realm, who address, from, dir, to, back string) {
	testing.SetRealm(testing.NewUserRealm(who))
	println("dig", from, dir, to+":", try(func() { world.Dig(cross(cur), from, dir, to, back) }))
}

func do(cur realm, who address, cmd string) {
	testing.SetRealm(testing.NewUserRealm(who))
	out := ""
	if why := try(func() { out = world.Do(cross(cur), cmd) }); why != "ok" {
		out = "refused: " + why
	}
	println(">", cmd)
	println(out)
}

func main(cur realm) {
	// The Threshold is open under gno test: the wing's owner digs one way
	// in, as the hall's owner digs the wing in from the Portal Hall.
	dig(cur, owner, "threshold", "south", "eastwing", "west")
	dig(cur, dana, "eastwing", "nook", "nook", "out")
	testing.SetRealm(testing.NewUserRealm(owner))
	world.SetOpen(cross(cur), "eastwing", true)
	dig(cur, dana, "eastwing", "nook", "nook", "out")
	dig(cur, dana, "eastwing", "nook2", "nook", "")
	dig(cur, mallory, "eastwing", "bare", "bare", "")
	dig(cur, erin, "eastwing", "nook", "attic", "")
	testing.SetRealm(testing.NewUserRealm(erin))
	println("erin undigs nook:", try(func() { world.Undig(cross(cur), "eastwing", "nook") }))
	for _, d := range []string{"pa", "pb", "pc", "pd", "pe", "pf", "pg", "ph", "pi"} {
		dig(cur, owner, "eastwing", d, "bare", "")
	}
	dig(cur, erin, "eastwing", "attic", "attic", "")
	dig(cur, owner, "eastwing", "pj", "bare", "")

	testing.SetRealm(testing.NewUserRealm(carol))
	world.Join(cross(cur), "carol")
	do(cur, carol, "s")
	do(cur, carol, "garden")
	do(cur, carol, "enter garden")
	do(cur, carol, "enter west")
	do(cur, carol, "step")
	do(cur, carol, "touch")
	do(cur, carol, "read book")
	do(cur, carol, "nook")
}

// Output:
// dig threshold south eastwing: ok
// dig eastwing nook nook: warren: you can only dig from a room you own, or from an open room to a room you own
// dig eastwing nook nook: ok
// dig eastwing nook2 nook: warren: you already have an exit from eastwing; an open room gives each builder one
// dig eastwing bare bare: warren: you can only dig from a room you own, or from an open room to a room you own
// dig eastwing nook attic: warren: eastwing already has an exit nook
// erin undigs nook: warren: you can only undig from a room you own, or an exit of an open room that leads to a room you own
// dig eastwing pa bare: ok
// dig eastwing pb bare: ok
// dig eastwing pc bare: ok
// dig eastwing pd bare: ok
// dig eastwing pe bare: ok
// dig eastwing pf bare: ok
// dig eastwing pg bare: ok
// dig eastwing ph bare: ok
// dig eastwing pi bare: ok
// dig eastwing attic attic: ok
// dig eastwing pj bare: warren: eastwing already has 12 exits
// > s
// == The Portal Hall, East Wing ==
// A long gallery off the Portal Hall, open to the stars like the hall itself, its back wall ringed with more portal arches. Builders open portals here too, and a signpost in the middle explains how. The hall is back to the west.
// Exits: west, nook, pa, pb, pc, pd, pe, pf, pg, ph, pi, attic
// > garden
// "garden" is not a command here. Type help to see what you can do.
// > enter garden
// You can't enter that here.
// > enter west
// You can't enter that here.
// > step
// "step" is not a command here. Type help to see what you can do.
// > touch
// Touch what?
// > read book
// You can't read that here.
// > nook
// == Dana's Nook ==
// A window seat piled with cushions, and nothing else at all.
// Exits: out
