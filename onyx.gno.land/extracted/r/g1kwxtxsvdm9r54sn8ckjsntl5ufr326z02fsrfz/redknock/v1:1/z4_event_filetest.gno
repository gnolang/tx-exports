// PKGPATH: gno.land/r/test/redknockevent
package redknockevent

import (
	"testing"

	"gno.land/p/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/engine/v1"
	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
)

// A recorded run emits one RunRecorded event with its day, player, score
// and rank; sending the same run again changes nothing and emits nothing.
// Realm spec 4.7. The run is a short one (the player places every tick and
// is knocked out in about 280 ticks), so the replay stays cheap.
func main(cur realm) {
	fay := testutils.TestAddress("fay")
	testing.SetRealm(testing.NewUserRealm(fay))

	day := redknock.Today()
	g := engine.New(engine.DaySeed(day, engine.DaySalt))
	in := make([]int, 0, engine.RunTicks)
	for !g.Done() {
		g.Step(8)
		in = append(in, 8)
	}
	tape := engine.EncodeTape(in)

	println(redknock.SubmitRun(cross(cur), day, tape, g.Score()))
	println(redknock.SubmitRun(cross(cur), day, tape, g.Score()))
}

// Output:
// 1
// 1

// Events:
// [
//   {
//     "type": "RunRecorded",
//     "attrs": [
//       {
//         "key": "day",
//         "value": "14288"
//       },
//       {
//         "key": "player",
//         "value": "g1veshjh6lta047h6lta047h6lta047h6lheyxvz"
//       },
//       {
//         "key": "score",
//         "value": "55"
//       },
//       {
//         "key": "rank",
//         "value": "1"
//       }
//     ],
//     "pkg_path": "gno.land/r/g1kwxtxsvdm9r54sn8ckjsntl5ufr326z02fsrfz/redknock/v1"
//   }
// ]
