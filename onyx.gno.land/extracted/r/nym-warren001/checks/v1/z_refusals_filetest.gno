// PKGPATH: gno.land/r/nym-warren001/zplayer

// The Rogues' Gallery: each refused exhibit and the world's exact refusal.
// The storage golden matches z_baseline_filetest.gno byte for byte: the
// refusals store nothing in the world, and the gallery's realm stores nothing.
package zplayer

import (
	"testing"

	_ "gno.land/r/nym-warren001/checks/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the room's owner under test
)

// try runs f and returns what it panicked with, or its output.
func try(f func() string) string {
	out := ""
	switch v := revive(func() { out = f() }).(type) {
	case nil:
		return out
	case string:
		return "refused: " + v
	case error:
		return "refused: " + v.Error()
	}
	return "panic"
}

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(author))
	world.Join(cross(cur), "author")
	world.Dig(cross(cur), "threshold", "east", "checks", "west")
	testing.SetRealm(testing.NewUserRealm(alice))
	world.Join(cross(cur), "alice")
	world.Do(cross(cur), "e")
	world.Do(cross(cur), "take ticket")
	for _, cmd := range []string{"teleport", "steal", "hoard", "paint door purple", "flood", "heist", "reenter"} {
		println(cmd+":", try(func() string { return world.Do(cross(cur), cmd) }))
	}
	println(world.Do(cross(cur), "inventory"))
}

// Output:
// teleport: refused: warren: room checks: move through an exit this room does not have: "vault"
// steal: refused: warren: room checks: take of an item the command did not name
// hoard: refused: warren: room checks: too many grants
// paint door purple: refused: warren: room checks: bad scene state "door=purple"
// flood: refused: warren: room checks: too many lines
// heist: refused: warren: room checks: move through an exit this room does not have: "vault"
// reenter: refused: warren: refused while a room's code is running
// You carry: gallery ticket (ticket, from The Rogues' Gallery).

// Storage:
// gno.land/r/nym-warren001/checks/v1: 0
// gno.land/r/nym-warren001/world/v1: 12549
// gno.land/r/nym-warren001/zplayer: 0
