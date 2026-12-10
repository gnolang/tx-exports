package defect

import (
	"strconv"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/arena"
)

type Defect struct{ Calls int }

var globalCalls int

func (d *Defect) Move(mine, theirs []bool) bool {
	d.Calls++
	globalCalls++
	return false
}

var obj = &Defect{}

func Register(cur realm) { arena.Register(cross(cur), "defect", obj) }

func Render(_ string) string {
	return "defect obj.Calls=" + strconv.Itoa(obj.Calls) + " globalCalls=" + strconv.Itoa(globalCalls)
}
