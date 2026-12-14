// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the west wing refuses, with the exact words: a portal while the
// wing is closed, a portal into a room the builder does not own, and words
// that are not portals. Then a portal opens and a bare name and "enter"
// both reach it.
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/fixtures/bare/v1"
	_ "gno.land/r/nym-warren001/fixtures/nook/v1"
	_ "gno.land/r/nym-warren001/rooms/westwing/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	owner   = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the wing's owner under gno test, and bare's
	dana    = address("g1v3skuc2lta047h6lta047h6lta047h6lf39m4h") // kittest.Addr("dana"), nook's owner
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
	dig(cur, owner, "threshold", "south", "westwing", "east")
	dig(cur, dana, "westwing", "nook", "nook", "out")
	testing.SetRealm(testing.NewUserRealm(owner))
	world.SetOpen(cross(cur), "westwing", true)
	dig(cur, mallory, "westwing", "bare", "bare", "")

	testing.SetRealm(testing.NewUserRealm(carol))
	world.Join(cross(cur), "carol")
	do(cur, carol, "s")
	do(cur, carol, "nook")
	do(cur, carol, "enter")
	do(cur, carol, "drink from the well")

	dig(cur, dana, "westwing", "nook", "nook", "out")
	do(cur, carol, "nook")
	do(cur, carol, "out")
	do(cur, carol, "enter the nook")
	do(cur, carol, "out")
	do(cur, carol, "hall")
}

// Output:
// dig threshold south westwing: ok
// dig westwing nook nook: warren: you can only dig from a room you own, or from an open room to a room you own
// dig westwing bare bare: warren: you can only dig from a room you own, or from an open room to a room you own
// > s
// == The Portal Hall, West Wing ==
// A garden wing off the Portal Hall, walled in clipped hedge and floored with moss, its portal arches standing among the ferns. Builders open portals here too, and a signpost by the well explains how. The hall is back to the east.
// Exits: east
// > nook
// "nook" is not a command here. Did you mean look?
// > enter
// Enter what?
// > drink from the well
// "drink" is not a command here. Type help to see what you can do.
// dig westwing nook nook: ok
// > nook
// == Dana's Nook ==
// A window seat piled with cushions, and nothing else at all.
// Exits: out
// > out
// == The Portal Hall, West Wing ==
// A garden wing off the Portal Hall, walled in clipped hedge and floored with moss, its portal arches standing among the ferns. Builders open portals here too, and a signpost by the well explains how. The hall is back to the east.
// Exits: east, nook
// > enter the nook
// == Dana's Nook ==
// A window seat piled with cushions, and nothing else at all.
// Exits: out
// > out
// == The Portal Hall, West Wing ==
// A garden wing off the Portal Hall, walled in clipped hedge and floored with moss, its portal arches standing among the ferns. Builders open portals here too, and a signpost by the well explains how. The hall is back to the east.
// Exits: east, nook
// > hall
// == The Threshold ==
// A wide hall of worn stone, warm with torchlight: the crossroads at the heart of the Warren. Its doors lead to the first rooms; builders open new ways in from the portal hall. Type look to see where you are, 'hello to greet whoever is here, and help for everything else.
// Exits: south
