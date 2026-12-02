package tavernboard

import "gno.land/r/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v0"

// MinScore is the minimum Hireling trust score needed to post (issue #9).
const MinScore int64 = 50

func Post(cur realm, text string) {
	if !hireling.IsTrusted(cur.Previous().Address(), MinScore) {
		panic("tavernboard: trust score too low")
	}
	panic("tavernboard: not implemented")
}

func Render(path string) string {
	return "# Tavern Board\n\nNot implemented yet."
}
