// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Archivist refuses: a player with no star chart, a chart from the
// wrong room, the iron door before three answers, a wrong answer and an
// empty one. Wrong answers change nothing.
//
// (No Storage golden: the world's storage delta for these files came out
// different when the whole suite ran than when one package ran alone.
// docs/arc.md has what each command stored on a local chain; every
// refusal stored 0 bytes.)
package zplayer

import (
	"testing"

	"gno.land/p/nym-warren001/templates/v1"
	_ "gno.land/r/nym-warren001/fixtures/mimic/v1"
	_ "gno.land/r/nym-warren001/rooms/archive/v1"
	_ "gno.land/r/nym-warren001/rooms/library/v1"
	_ "gno.land/r/nym-warren001/rooms/observatory/v1"
	_ "gno.land/r/nym-warren001/rooms/tinker/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	bob    = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu") // kittest.Addr("bob")
	author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the rooms' owner under test
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(author))
	for _, d := range [][4]string{
		{"threshold", "east", "library", "west"}, {"library", "up", "observatory", "down"},
		{"library", "north", "tinker", "south"}, {"library", "down", "archive", "up"}, {"library", "east", "mimic", "west"},
	} {
		world.Dig(cross(cur), d[0], d[1], d[2], d[3])
	}
	// run plays commands; show prints what each one answers. Both play as
	// whoever main last made the caller: testing.SetRealm inside a closure
	// does not change who the world sees.
	run := func(cmds ...string) {
		for _, c := range cmds {
			world.Do(cross(cur), c)
		}
	}
	show := func(cmds ...string) {
		for _, c := range cmds {
			println("> " + c)
			println(world.Do(cross(cur), c))
		}
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	world.Join(cross(cur), "bob")
	run("e", "d")
	show("talk to archivist", "answer owl", "owl", "n")
	run("u", "e", "buy chart", "w", "d")
	show("talk to archivist")

	testing.SetRealm(testing.NewUserRealm(alice))
	world.Join(cross(cur), "alice")
	code := templates.Code("gno.land/r/nym-warren001/rooms/observatory/v1", alice, 4)
	run("e", "answer star", "n", "assemble lens", "s", "u", "dial "+code+" on telescope", "d", "d")
	show("answer nothing at all", "answer", "n")
}

// Output:
// > talk to archivist
// The brass face opens one eye. "I keep the records of those who have charted a star. Come back with your chart from the observatory, above the library."
// > answer owl
// The brass face opens one eye. "I keep the records of those who have charted a star. Come back with your chart from the observatory, above the library."
// > owl
// "owl" is not a command here. Type help to see what you can do.
// > n
// The iron door does not move. The Archivist opens it for those who have answered its three questions.
// > talk to archivist
// The brass face opens one eye and squints at your chart. "That was not drawn in the observatory. I keep the records of those who have charted a star there, above the library."
// > answer nothing at all
// "No," says the Archivist. "Look again, and look closely." "Question 1 of three: What keeps watch from the observatory's parapet?" (answer <words>)
// > answer
// Answer what? "Question 1 of three: What keeps watch from the observatory's parapet?" (answer <words>)
// > n
// The iron door does not move. The Archivist opens it for those who have answered its three questions.
