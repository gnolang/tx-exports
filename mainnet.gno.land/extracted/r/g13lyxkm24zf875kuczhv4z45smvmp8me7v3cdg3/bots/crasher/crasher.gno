// Package crasher is a test bot for the Realm Rumble referee. It plays
// normally for five turns, then panics on every move.
package crasher

import (
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
)

type Bot struct{}

func (Bot) Move(v *trails.View) trails.Dir {
	if v.Turn() >= 5 {
		panic("crasher: deliberate crash")
	}
	return v.Heading()
}

func init(cur realm) { rumble.RegisterTest(cross(cur), "crasher", &Bot{}) }

func Render(_ string) string {
	return "# crasher\n\nA test bot for the referee: it panics from turn 5. See the referee page on Realm Rumble.\n"
}
