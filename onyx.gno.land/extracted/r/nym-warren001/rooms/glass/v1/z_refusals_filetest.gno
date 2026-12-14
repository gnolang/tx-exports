// PKGPATH: gno.land/r/nym-warren001/zplayer

// What the Glass Room refuses: its door before the whisper, one word, a
// wrong first word, a right first word with a wrong second, and another
// player's words. First answers any caller, a realm like this one or a
// vm/qeval query, and changes nothing.
//
// (No Storage golden: the world's storage delta for these files came out
// different when the whole suite ran than when one package ran alone.
// docs/arc.md has what each command stored on a local chain; every
// refusal stored 0 bytes.)
package zplayer

import (
	"testing"

	"gno.land/r/nym-warren001/rooms/glass/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	alice  = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh") // kittest.Addr("alice")
	bob    = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu") // kittest.Addr("bob")
	author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the room's owner under test
)

func main(cur realm) {
	testing.SetRealm(testing.NewUserRealm(author))
	world.Dig(cross(cur), "threshold", "east", "glass", "out")
	println("First(alice):", glass.First(alice), "First(bob):", glass.First(bob))

	testing.SetRealm(testing.NewUserRealm(alice))
	world.Join(cross(cur), "alice")
	world.Do(cross(cur), "e")
	for _, c := range []string{
		"n",
		"whisper amber",
		"whisper saffron hg04d",
		"whisper amber uhdv3",
		"whisper saffron uhdv3",
		"answer amber hg04d",
	} {
		println("> " + c)
		println(world.Do(cross(cur), c))
	}
}

// Output:
// First(alice): amber First(bob): saffron
// > n
// The smoked glass door does not move. It opens only for someone who has whispered their two words to it.
// > whisper amber
// The door wants two words: whisper <first> <second>.
// > whisper saffron hg04d
// The glass stays dark. Your first word is not the one it waits for.
// > whisper amber uhdv3
// The glass warms at your first word, then darkens again at the second.
// > whisper saffron uhdv3
// The glass stays dark. Your first word is not the one it waits for.
// > answer amber hg04d
// "answer" is not a command here. Type help to see what you can do.
