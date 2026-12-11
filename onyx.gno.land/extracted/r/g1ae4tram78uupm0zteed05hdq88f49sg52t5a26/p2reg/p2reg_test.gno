package p2reg

import (
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/p2eng"
)

func TestShapes(cur realm, t *testing.T) {
	for _, k := range []string{"a", "b", "c", "d", "e"} {
		Setup(cross(cur), k)
	}
	got := p2eng.Run(cross(cur), "", 0)
	t.Log(got, Memo())
}
