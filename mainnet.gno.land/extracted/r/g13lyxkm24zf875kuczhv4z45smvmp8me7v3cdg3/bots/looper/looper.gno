// Package looper is a test bot for the Realm Rumble referee. From turn 3 it
// loops forever, burning all the gas its transaction has.
package looper

import (
	"gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
	"gno.land/r/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/rumble"
)

type Bot struct{}

func (Bot) Move(v *trails.View) trails.Dir {
	if v.Turn() >= 3 {
		for i := 0; ; i++ {
		}
	}
	return v.Heading()
}

func init(cur realm) { rumble.RegisterTest(cross(cur), "looper", &Bot{}) }

func Render(_ string) string {
	return "# looper\n\nA test bot for the referee: it loops forever from turn 3. See the referee page on Realm Rumble.\n"
}
