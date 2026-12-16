// PKGPATH: gno.land/r/nym-warren001/zcrowd

// The page on a world whose map has outgrown it: two builders dig seventy
// rooms east and west of the spawn, the Threshold. The map is then too
// large to fit, so it is not drawn and the spawn's picture is drawn in its
// place, as the bytes the world's own page shows it with.
//
// The map grows by some 210 bytes of SVG a room (6,280 with six rooms, as
// in z_render_filetest.gno, and 16,746 with 56), and it no longer fits
// beside the page's text at about 65 rooms within five cells of the spawn.
package zcrowd

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-warren001/kit/v1"
	home "gno.land/r/nym-warren001/home"
	world "gno.land/r/nym-warren001/world/v1"
)

type dig struct{ from, dir, to, back string }

// side is a row of five rooms leading dir from the Threshold, and a column
// of three rooms north and three south of each.
func side(dir, back, prefix string) []dig {
	var out []dig
	prev := "threshold"
	for i := 1; i <= 5; i++ {
		head := prefix + strconv.Itoa(i)
		out = append(out, dig{prev, dir, head, back})
		prev = head
		n, s := head, head
		for j := 1; j <= 3; j++ {
			nn, ss := head+"n"+strconv.Itoa(j), head+"s"+strconv.Itoa(j)
			out = append(out, dig{n, "north", nn, "south"}, dig{s, "south", ss, "north"})
			n, s = nn, ss
		}
	}
	return out
}

func build(cur realm, builder address, digs []dig) {
	testing.SetOriginCaller(builder)
	for _, d := range digs {
		testing.SetRealm(testing.NewCodeRealm("gno.land/r/crowd/" + d.to + "/v1"))
		world.RegisterRoom(cross(cur), kit.Spec{Owner: builder, Title: "The Room Called " + d.to}, nil, nil)
	}
	testing.SetRealm(testing.NewUserRealm(builder))
	for _, d := range digs {
		world.Dig(cross(cur), d.from, d.dir, d.to, d.back)
	}
}

func main(cur realm) {
	east, west := side("east", "west", "e"), side("west", "east", "w")
	build(cur, testutils.TestAddress("eastbuilder"), east)
	build(cur, testutils.TestAddress("westbuilder"), west)
	println("rooms dug:", len(east)+len(west))

	page := home.Render("")
	println("within 32000 bytes:", len(page) <= 32000)
	println("map drawn:", strings.Contains(page, "![The map"))
	const open = "![The room newcomers arrive in, as it is now]("
	i := strings.Index(page, open)
	println("the spawn's picture drawn:", i >= 0, "pictures:", strings.Count(page, "](data:"))
	if i < 0 {
		return
	}
	uri := page[i+len(open):]
	uri = uri[:strings.IndexByte(uri, ')')]
	println("as on the world's page:", strings.Contains(world.Render(""), "]("+uri+")"))
	println("the ghost link follows:", strings.Contains(page, "(/r/nym-warren001/world/v1:ghost/threshold)"))
}

// Output:
// rooms dug: 70
// within 32000 bytes: true
// map drawn: false
// the spawn's picture drawn: true pictures: 1
// as on the world's page: true
// the ghost link follows: true
