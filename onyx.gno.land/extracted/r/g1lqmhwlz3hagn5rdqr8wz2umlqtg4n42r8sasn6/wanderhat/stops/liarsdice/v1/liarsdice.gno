// Package liarsdice is the Wanderhat checker for the "liarsdice" stop. It reads the app's
// own on-chain records for the signer and, if they really used the app,
// asks the Hearth to stamp their gnome. It holds no state of its own.
package liarsdice

import (
	"strconv"
	"strings"

	app "gno.land/r/g1hjjn0nfavfc669syed24yh2wwqvdqz0drqdne4/liarsdice"
	hearth "gno.land/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1"
)

const stopKey = "liarsdice"

// Visit checks your Liar's Dice record and stamps your gnome.
func Visit(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("visit from your own wallet")
	}
	who := prev.Address()
	ok, evidence := check(who)
	if !ok {
		panic("finish a game of Liar's Dice first")
	}
	hearth.Stamp(cross(cur), stopKey, evidence)
}

// Ready reports whether addr would pass this check right now.
func Ready(addr address) bool {
	ok, _ := check(addr)
	return ok
}

func Render(path string) string {
	return "# Wanderhat stop: Liar's Dice\n\nPlay a round of Liar's Dice at the Gnome Tavern on [Liar's Dice](/r/g1hjjn0nfavfc669syed24yh2wwqvdqz0drqdne4/liarsdice).\n\n" +
		"Then call [Visit](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/stops/liarsdice/v1$help&func=Visit) from the same wallet. " +
		"Your gnome gets its item at [the Hearth](/r/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/wanderhat/v1).\n"
}

func check(who address) (bool, string) {
	// PlayerJSON starts with {"played":N,...
	s := app.PlayerJSON(who.String())
	const pre = `{"played":`
	if !strings.HasPrefix(s, pre) {
		return false, ""
	}
	end := strings.IndexByte(s[len(pre):], ',')
	if end < 0 {
		return false, ""
	}
	n, err := strconv.Atoi(s[len(pre) : len(pre)+end])
	if err != nil || n <= 0 {
		return false, ""
	}
	return true, strconv.Itoa(n) + " games of Liar's Dice"
}
