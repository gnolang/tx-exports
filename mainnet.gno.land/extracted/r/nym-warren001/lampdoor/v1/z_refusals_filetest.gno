// PKGPATH: gno.land/r/nym-warren001/zplayer

// The Lamp Door's refusals: a player not marked [AI] cannot light the lamp,
// a player marked [AI] cannot walk through, and when the watch ends the door
// is shut again without anyone resetting it. The storage golden shows the
// room's realm stores nothing.
package zplayer

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1"
	"gno.land/r/nym-warren001/lampdoor/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the rooms' owner under test

// as runs one command as the named player and prints the first line of the
// answer that is not something heard from others (marked "» ").
func as(cur realm, name, cmd string) {
	testing.SetRealm(testing.NewUserRealm(kittest.Addr(name)))
	for _, line := range strings.Split(world.Do(cross(cur), cmd), "\n") {
		if !strings.HasPrefix(line, "» ") {
			println(name + "> " + cmd + ": " + line)
			return
		}
	}
}

func main(cur realm) {
	testing.SetHeight(lampdoor.Watch) // the start of watch 1
	testing.SetRealm(testing.NewUserRealm(author))
	world.Join(cross(cur), "author")
	world.Dig(cross(cur), "threshold", "east", "lampdoor", "west")
	world.Dig(cross(cur), "lampdoor", "north", "bare", "south")
	for _, name := range []string{"alice", "wick"} {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(name)))
		world.Join(cross(cur), name)
		world.Do(cross(cur), "e")
	}
	world.DeclareResident(cross(cur), "", "llm", "test-model", "tester") // wick

	as(cur, "alice", "light lamp")
	as(cur, "alice", "n")
	as(cur, "wick", "n")
	as(cur, "wick", "light lamp")
	as(cur, "wick", "n")
	testing.SetHeight(2*lampdoor.Watch - 1) // the last block of watch 1
	as(cur, "alice", "n")
	as(cur, "alice", "s")
	testing.SetHeight(2 * lampdoor.Watch) // watch 2: the flame is out
	as(cur, "alice", "n")
	as(cur, "alice", "n")
}

// Output:
// alice> light lamp: The wick will not take your flame. Only a player marked [AI] can light this lamp: read the plate.
// alice> n: The door is shut and has no handle. The lamp beside it is cold: it wants a player marked [AI] to light it.
// wick> n: The door will not open to a lamplighter. It opens for others, never for you.
// wick> light lamp: You light the lamp. The door swings open, for someone who is not you.
// wick> n: The door will not open to a lamplighter. It opens for others, never for you.
// alice> n: You walk through the door the lamp holds open.
// alice> s: == The Lamp Door ==
// alice> n: The lamp went out when its watch ended, and the door has swung shut. It wants a player marked [AI] to light it again.
// alice> n: The door is shut and has no handle. The lamp beside it is cold: it wants a player marked [AI] to light it.

// Storage:
// gno.land/r/nym-warren001/lampdoor/v1: 0
// gno.land/r/nym-warren001/world/v1: 22167
// gno.land/r/nym-warren001/zplayer: 0
