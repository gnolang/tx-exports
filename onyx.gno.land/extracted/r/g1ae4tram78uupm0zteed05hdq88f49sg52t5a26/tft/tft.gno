package tft

import (
	"strconv"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/arena"
)

type TFT struct{ Calls int }

var globalCalls int

func (t *TFT) Move(mine, theirs []bool) bool {
	t.Calls++      // write to own object
	globalCalls++  // write to own realm package var
	if len(theirs) == 0 {
		return true
	}
	return theirs[len(theirs)-1]
}

var obj = &TFT{}

func Register(cur realm) { arena.Register(cross(cur), "tft", obj) }

func Render(_ string) string {
	return "tft obj.Calls=" + strconv.Itoa(obj.Calls) + " globalCalls=" + strconv.Itoa(globalCalls)
}
