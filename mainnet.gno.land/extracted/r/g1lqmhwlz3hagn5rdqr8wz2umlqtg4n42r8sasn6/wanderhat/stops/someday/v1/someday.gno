// Package someday is the Wanderhat checker for the "someday" stop. It reads
// Someday's own on-chain outbox for the signer and, if they have sealed at
// least one time capsule that was not canceled, asks the Hearth to stamp
// their gnome. It holds no state.
package someday

import (
	"strconv"
	"strings"

	app "gno.land/r/g15mhhh6zg05lnarruds46u690mpgjfxad0nlzah/someday"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "someday"

// Visit checks your Someday outbox and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("seal one time capsule in Someday first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Someday\n\nSeal one time capsule (call Seal) on [Someday](/r/g15mhhh6zg05lnarruds46u690mpgjfxad0nlzah/someday): a letter that unlocks later, for anyone, even yourself.\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/someday/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

// check counts the capsules in the signer's outbox (Someday returns up to 50,
// newest first) and passes if at least one was not canceled.
func check(who address) (bool, string) {
	out := app.OutboxJSON(who, 50)
	total := strings.Count(out, "\"status\":")
	canceled := strings.Count(out, "\"status\":\"canceled\"")
	live := total - canceled
	if live < 1 {
		return false, ""
	}
	return true, "sealed " + strconv.Itoa(live) + " Someday time capsule(s)"
}
