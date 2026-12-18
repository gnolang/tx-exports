// Package gnomestop is the Wanderhat checker for the "bellcote" stop.
// It reads Bellcote's own on-chain record for the signer and, if they have
// linked a chat (so Bellcote can reach them), asks the Hearth to stamp
// their gnome. It holds no state of its own.
package gnomestop

import (
	bell "gno.land/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/bell/v4"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "bellcote"

// Visit checks that you have linked a chat to Bellcote and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	if !bell.IsLinked(prev.Address()) {
		panic("link a chat to Bellcote first: bellcote.vercel.app")
	}
	hearth.Stamp(cross(cur), stopKey, "linked a chat to Bellcote")
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool { return bell.IsLinked(addr) }

func Render(path string) string {
	return "# Wanderhat stop: Bellcote\n\n" +
		"Link a Telegram or Discord chat to your wallet at [bellcote.vercel.app](https://bellcote.vercel.app), " +
		"so gno.land apps can ping you.\n\n" +
		"Then call [Visit](/r/g1vnnne2qlv0uxesvga7tqse7dhen4jt0sra2cp5/gnomestop/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}
