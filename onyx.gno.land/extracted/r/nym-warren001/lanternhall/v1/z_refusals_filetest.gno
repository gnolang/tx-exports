// PKGPATH: gno.land/r/nym-warren001/zplayer

// The Lantern Hall's refusals: one lantern each in a watch, a shut gate
// until all seven burn, an open gate only for those who lit one, and a dark
// hall again when the watch ends, without anyone resetting it. The storage
// golden shows the room's realm stores nothing.
package zplayer

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	_ "gno.land/r/nym-warren001/fixtures/bare/v1"
	"gno.land/r/nym-warren001/lanternhall/v1"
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
	testing.SetHeight(lanternhall.Watch) // the start of watch 1
	testing.SetRealm(testing.NewUserRealm(author))
	world.Join(cross(cur), "author")
	world.Dig(cross(cur), "threshold", "east", "lanternhall", "west")
	world.Dig(cross(cur), "lanternhall", "north", "bare", "south")
	players := []string{"ann", "ben", "cal", "dee", "eve", "fay", "gus", "hal"}
	for _, name := range players {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr(name)))
		world.Join(cross(cur), name)
		world.Do(cross(cur), "e")
	}

	as(cur, "ann", "light")
	as(cur, "ann", "light")
	as(cur, "ann", "n")
	for _, name := range players[1:7] {
		as(cur, name, "light")
	}
	as(cur, "hal", "n")
	as(cur, "ann", "n")
	as(cur, "ann", "s")
	testing.SetHeight(2 * lanternhall.Watch) // watch 2: every flame is out
	as(cur, "ann", "n")
	as(cur, "ann", "count")
}

// Output:
// ann> light: You light the first lantern. 1 of seven burn this watch.
// ann> light: You have lit a lantern this watch already. One each.
// ann> n: The gate is shut. 1 of seven lanterns burn this watch; it opens when all seven do.
// ben> light: You light the second lantern. 2 of seven burn this watch.
// cal> light: You light the third lantern. 3 of seven burn this watch.
// dee> light: You light the fourth lantern. 4 of seven burn this watch.
// eve> light: You light the fifth lantern. 5 of seven burn this watch.
// fay> light: You light the sixth lantern. 6 of seven burn this watch.
// gus> light: You light the seventh lantern. 7 of seven burn this watch.
// hal> n: The gate stands open, but only for those who lit a lantern this watch. Light one first: light.
// ann> n: You walk through the open gate.
// ann> s: == The Lantern Hall ==
// ann> n: The gate is shut. 0 of seven lanterns burn this watch; it opens when all seven do.
// ann> count: 0 of seven lanterns burn this watch. The watch ends in 24615 blocks.

// Storage:
// gno.land/r/nym-warren001/lanternhall/v1: 0
// gno.land/r/nym-warren001/world/v1: 44291
// gno.land/r/nym-warren001/zplayer: 0
