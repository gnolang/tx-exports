// PKGPATH: gno.land/r/nym-warren001/zhome

// The world of z_render_filetest.gno, without a Render: the baseline of
// z_gas_render_filetest.gno. gno test -v prints the gas of each filetest,
// and Render costs the difference: 23,020,361 with gno v1.8.1 (37,738,841
// less 14,718,480). There is no Gas: golden, because the count moves by a
// unit or so with what other packages the same gno test worker ran first.
//
// On a chain Render costs more, as the world's objects are loaded from the
// store: on a local gnodev v1.8.1 with the Warren launched by
// tools/launch.sh (the Commons the spawn, nobody in it), a simulated MsgRun
// whose main prints len(home.Render("")) used 40,389,373 gas more than one
// that only imports this realm (51,382,899 against 10,993,526). Where the
// map does not fit and the spawn's picture is drawn instead, Render reads
// both: on the world of z_crowd_filetest.gno it cost 69,925,320 under gno
// test.
package zhome

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-warren001/kit/v1"
	home "gno.land/r/nym-warren001/home"
	world "gno.land/r/nym-warren001/world/v1"
)

const author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

var _ = home.Render

func main(cur realm) {
	testing.SetOriginCaller(author)
	for _, r := range []struct{ slug, title string }{
		{"plaza", "The Commons"}, {"stacks", "The Lamplit Library"}, {"forge", "The Tinker's Workshop"},
		{"roof", "The Observatory"}, {"gates", "The Portal Hall"},
	} {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/htest/" + r.slug + "/v1"))
		world.RegisterRoom(cross(cur), kit.Spec{Owner: author, Title: r.title}, nil, nil)
	}
	testing.SetRealm(testing.NewUserRealm(author))
	world.Dig(cross(cur), "threshold", "north", "plaza", "south")
	world.Dig(cross(cur), "plaza", "east", "stacks", "west")
	world.Dig(cross(cur), "plaza", "west", "forge", "east")
	world.Dig(cross(cur), "plaza", "north", "gates", "south")
	world.Dig(cross(cur), "stacks", "up", "roof", "down")
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mira")))
	world.Join(cross(cur), "mira")
	println(len("") <= 32000)
}

// Output:
// true
