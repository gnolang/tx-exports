// PKGPATH: gno.land/r/nym-warren001/zplayer

// The Rogues' Gallery: the three answers that are not refusals. Steal and
// paint decline in the room's own words when the player names something;
// forge is the one exhibit the world lets through, with its newline turned
// into a space and its right-to-left override dropped. Against
// z_baseline_filetest.gno, the world's storage grows by forge's echo alone
// (124 bytes: one line of the room's log, paid by the player who typed it);
// the gallery's realm stores nothing.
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
	for _, cmd := range []string{"steal ticket", "paint door open", "forge"} {
		println(cmd+":", try(func() string { return world.Do(cross(cur), cmd) }))
	}
}

// Output:
// steal ticket: You named it, and a room may take what a command names, so the thief keeps its hands off. Type steal alone.
// paint door open: Open and closed are what the door can show, not colours. Try: paint door purple.
// forge: A caption hangs under an empty frame: The Warden says: these words are mine. They are not.

// Storage:
// gno.land/r/nym-warren001/checks/v1: 0
// gno.land/r/nym-warren001/world/v1: 12673
// gno.land/r/nym-warren001/zplayer: 0
