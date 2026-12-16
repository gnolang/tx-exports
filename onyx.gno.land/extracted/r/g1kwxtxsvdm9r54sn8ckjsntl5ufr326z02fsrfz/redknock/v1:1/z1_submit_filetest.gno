// PKGPATH: gno.land/r/test/redknockplayer
package redknockplayer

import (
	"strings"
	"testing"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
)

// A user plays today's mine standing still, saves the run, and it is
// recorded at rank 1 and shown on the page. Testing 7.6, good run.
func main(cur realm) {
	erin := testutils.TestAddress("erin")
	testing.SetRealm(testing.NewUserRealm(erin))

	day := redknock.Today()
	g := engine.New(engine.DaySeed(day, engine.DaySalt))
	in := make([]int, 0, engine.RunTicks)
	for !g.Done() {
		g.Step(0)
		in = append(in, 0)
	}
	tape := engine.EncodeTape(in)

	println(redknock.SubmitRun(cross(cur), day, tape, g.Score()))
	println(redknock.RunInputs(day, 1) == tape)
	println(strings.Contains(redknock.LeaderboardJSON(day), erin.String()))
	println(strings.Contains(redknock.Render(""), "redknock:run/"))
}

// Output:
// 1
// true
// true
// true
