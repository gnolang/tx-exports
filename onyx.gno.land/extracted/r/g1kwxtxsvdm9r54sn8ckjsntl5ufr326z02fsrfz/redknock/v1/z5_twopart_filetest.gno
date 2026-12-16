// PKGPATH: gno.land/r/test/redknocktwopart
package redknocktwopart

import (
	"strings"
	"testing"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
)

// A user plays a long run with the autopilot and saves it in two parts:
// StartRun checks the first half and keeps it, FinishRun checks the rest
// and records it at rank 1. Realm spec 4.12.
func main(cur realm) {
	gail := testutils.TestAddress("gail")
	testing.SetRealm(testing.NewUserRealm(gail))

	day := redknock.Today()
	g := engine.New(engine.DaySeed(day, engine.DaySalt))
	in := make([]int, 0, engine.RunTicks)
	for !g.Done() {
		v := g.Autopilot(7)
		g.Step(v)
		in = append(in, v)
	}
	tape := engine.EncodeTape(in)

	println(len(in) > redknock.PartTicks())
	println(redknock.StartRun(cross(cur), day, tape, g.Score()))
	println(strings.Contains(redknock.PendingJSON(gail.String()), `"upTo":1200`))
	println(redknock.LeaderboardJSON(day))
	println(redknock.FinishRun(cross(cur)))
	println(redknock.PendingJSON(gail.String()))
	println(redknock.RunInputs(day, 1) == tape)
	println(redknock.CancelRun(cross(cur)))
}

// Output:
// true
// -1
// true
// []
// 1
// {}
// true
// false
