// PKGPATH: gno.land/r/nym-warren001/zhome

// One Render on the world of z_render_filetest.gno. Render costs this
// filetest's gas less z_gas_base_filetest.gno's (see there).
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
	println(len(home.Render("")) <= 32000)
}

// Output:
// true
