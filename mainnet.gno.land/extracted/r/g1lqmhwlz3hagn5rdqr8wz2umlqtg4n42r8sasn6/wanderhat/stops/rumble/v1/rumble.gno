// Package rumble is the Wanderhat checker for the "rumble" stop. Realm Rumble
// has no per-wallet list of bots, so the player names their bot: the checker
// reads that bot's entry and stamps the gnome if the signer owns it and it has
// played at least one rated match. It holds no state.
package rumble

import (
	"strconv"
	"strings"

	app "gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "rumble"

// Visit checks that you own the bot called bot in Realm Rumble and that it has
// played a match, then stamps your gnome.
func Visit(cur realm, bot string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	ok, evidence, why := check(prev.Address(), strings.TrimSpace(bot))
	if !ok {
		panic(why)
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass with the bot called bot right now.
func Ready(addr address, bot string) bool {
	ok, _, _ := check(addr, strings.TrimSpace(bot))
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Realm Rumble\n\nBuild a bot on [Realm Rumble](/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble) (CreateBot needs no code) and play one match with it (Play).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/rumble/v1$help&func=Visit) from the same wallet with your bot's name. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address, bot string) (bool, string, string) {
	if bot == "" {
		return false, "", "type the name of your Realm Rumble bot"
	}
	e := app.GetBot(bot)
	if e == nil {
		return false, "", "there is no Realm Rumble bot called " + bot
	}
	if e.Owner != who {
		return false, "", "the bot " + bot + " belongs to another wallet"
	}
	played := e.Wins + e.Losses + e.Draw
	if played < 1 {
		return false, "", "your bot " + bot + " has not played a match yet: press Play in Realm Rumble first"
	}
	return true, "built the Realm Rumble bot " + bot + " (" + strconv.Itoa(played) + " match(es) played)", ""
}
