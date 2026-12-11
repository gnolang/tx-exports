package p2reg

import (
	"strconv"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/p2law"
	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/p2eng"
)

var memo int // registrar state touched by closure (e)

// (d) r/ top-level func
func RTop(x int) int { return 100 / x }

func Memo() string { return strconv.Itoa(memo) }
func Render(_ string) string { return "memo=" + strconv.Itoa(memo) }

// tx1: hand over one shape
func Setup(cur realm, kind string) {
	switch kind {
	case "a":
		p2eng.Store(cross(cur), "a_p_topfunc", p2law.Top)
	case "b":
		p2eng.Store(cross(cur), "b_p_methodvalue", p2law.V{D: 0}.Apply)
	case "c":
		k := 100
		p2eng.Store(cross(cur), "c_r_closure", func(x int) int { return k / x })
	case "d":
		p2eng.Store(cross(cur), "d_r_topfunc", RTop)
	case "e":
		p2eng.Store(cross(cur), "e_r_closure_writes_state", func(x int) int { memo++; return 100 / x })
	default:
		panic("kind")
	}
}
