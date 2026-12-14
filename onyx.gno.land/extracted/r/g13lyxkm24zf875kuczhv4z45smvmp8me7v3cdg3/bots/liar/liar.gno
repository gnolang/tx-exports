// Package liar is a test bot for the Realm Rumble referee. It answers with a
// move that doesn't exist.
package liar

import (
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
)

type Bot struct{}

func (Bot) Move(v *trails.View) trails.Dir {
	if v.Turn() >= 2 {
		return trails.Dir(42)
	}
	return v.Heading()
}

func init(cur realm) { rumble.RegisterTest(cross(cur), "liar", &Bot{}) }

func Render(_ string) string {
	return "# liar\n\nA test bot for the referee: it answers with an invalid move from turn 2. See the referee page on Realm Rumble.\n"
}
