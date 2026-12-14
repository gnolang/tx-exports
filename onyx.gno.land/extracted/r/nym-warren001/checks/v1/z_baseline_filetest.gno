// PKGPATH: gno.land/r/nym-warren001/zplayer

// The Rogues' Gallery: the setup of z_refusals_filetest.gno with no exhibit,
// so the two storage goldens can be compared.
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
	println(world.Do(cross(cur), "inventory"))
}

// Output:
// You carry: gallery ticket (ticket, from The Rogues' Gallery).

// Storage:
// gno.land/r/nym-warren001/checks/v1: 0
// gno.land/r/nym-warren001/world/v1: 12549
// gno.land/r/nym-warren001/zplayer: 0
