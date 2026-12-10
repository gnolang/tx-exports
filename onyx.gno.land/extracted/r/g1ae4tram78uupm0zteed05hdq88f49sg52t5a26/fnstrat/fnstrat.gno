package fnstrat

import (
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/arena"
)

var calls int

func tft(mine, theirs []bool) bool {
	calls++
	if len(theirs) == 0 {
		return true
	}
	return theirs[len(theirs)-1]
}

func defect(mine, theirs []bool) bool { return false }

func RegisterAll(cur realm) {
	arena.RegisterFn(cross(cur), "fn-tft", tft)
	arena.RegisterFn(cross(cur), "fn-defect", defect)
}

func RegisterClosure(cur realm) {
	n := 0
	arena.RegisterFn(cross(cur), "fn-closure", func(mine, theirs []bool) bool { n++; return n%2 == 0 })
}
