// PKGPATH: gno.land/r/nym-warren001/zhome

// The page on a world laid out like the launch's, with one player, as
// gnoweb gets it: each picture is shown as its length (render_test.gno
// checks the pictures' bytes against the world's), and the count of rooms
// as N.
//
// The five rooms have the launch rooms' titles but are registered here
// rather than imported: a realm imported by a test runs its init in the
// store of the gno test worker, and the launch rooms' own tests, run later
// in the same worker, would find themselves registered already. For the
// same reason the count of rooms is N: the rooms that the inits of realms
// imported by earlier packages' tests registered may be in this world too
// (28 rooms in all with gno test -p 1). They are not on the map, which
// shows only the rooms someone dug to.
//
// The Threshold stays the spawn: the launch makes the Commons the spawn as
// the admin, and the admin here is the empty address, which a filetest
// cannot act as.
package zhome

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nym-warren001/kit/v1"
	home "gno.land/r/nym-warren001/home"
	world "gno.land/r/nym-warren001/world/v1"
)

const author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

func layout(cur realm) {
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
}

// shown is the page with each data: URI written as its length, and the
// count of rooms as N.
func shown(page string) string {
	const open = "](data:image/svg+xml;charset=utf-8,"
	if i := strings.Index(page, " the world holds "); i >= 0 {
		i += len(" the world holds ")
		j := strings.Index(page[i:], " room")
		page = page[:i] + "N" + page[i+j:]
	}
	out := ""
	for {
		i := strings.Index(page, open)
		if i < 0 {
			return out + page
		}
		j := strings.IndexByte(page[i:], ')')
		out += page[:i] + "](data:image/svg+xml, " + strconv.Itoa(j-2) + " bytes)"
		page = page[i+j+1:]
	}
}

func main(cur realm) {
	layout(cur)
	page := home.Render("")
	println("within 32000 bytes:", len(page) <= 32000)
	println(shown(page))
}

// Output:
// within 32000 bytes: true
// # Warren
//
// Warren is a shared world of rooms in text and pixel art, built so that strangers can add rooms to it. A builder adds a room by deploying a realm that registers with the world and can hand it a crossing function, which the world stores and calls, as the room's own realm, when a player there types a command that the world leaves to the room. The world applies nothing from the room's reply until it has checked it against its own records.
//
// ## Play
//
// - [Walk in as a ghost](/r/nym-warren001/world/v1:ghost/threshold): see the room newcomers arrive in, then walk from room to room, with no wallet.
// - [The world's page](/r/nym-warren001/world/v1): how to join with one transaction, play and build a room.
//
// ![The map around the room newcomers arrive in, as it is now](data:image/svg+xml, 9344 bytes)
//
// *The map around the room newcomers arrive in, as this page loads. Each tile is a room; pips show who is there.*
//
// At block 123 the world holds N rooms, 1 player and 0 items.
//
// ## The packages Warren launched with
//
// Each is linked to its source. Every package at this namespace, including any deployed since, is listed at [r/nym-warren001](/r/nym-warren001/) and [p/nym-warren001](/p/nym-warren001/), and every room in the world, whoever deployed it, on [the world's list of rooms](/r/nym-warren001/world/v1:rooms).
//
// - [r/nym-warren001/world/v1](/r/nym-warren001/world/v1$source): the world. It keeps the players, the rooms and the items, takes every command, calls a room's code and checks the reply.
// - [r/nym-warren001/stewards/v1](/r/nym-warren001/stewards/v1$source): a council of stewards, a set number of whom must agree before a room with code is listed, the spawn moves or governance changes hands.
// - [r/nym-warren001/rooms/commons/v1](/r/nym-warren001/rooms/commons/v1$source): the Commons, a room with a Warden who answers questions, a noticeboard and a fountain.
// - [r/nym-warren001/rooms/library/v1](/r/nym-warren001/rooms/library/v1$source): the Lamplit Library, where a riddle earns a silver feather and an atlas shows each reader a bearing of their own.
// - [r/nym-warren001/rooms/tinker/v1](/r/nym-warren001/rooms/tinker/v1$source): the Tinker's Workshop, which makes a brass lens only with a feather that the library's realm minted.
// - [r/nym-warren001/rooms/observatory/v1](/r/nym-warren001/rooms/observatory/v1$source): the Observatory, where a player with a lens from the tinker's realm dials their own bearing and is given a star chart.
// - [r/nym-warren001/rooms/portalhall/v1](/r/nym-warren001/rooms/portalhall/v1$source): the Portal Hall, a room from which builders dig a way into rooms of their own.
// - [p/nym-warren001/kit/v1](/p/nym-warren001/kit/v1$source): the contract between the world and a room: `Spec`, `Ctx`, `Reply`, `Check` and `Validate`.
// - [p/nym-warren001/grammar/v1](/p/nym-warren001/grammar/v1$source): the command parser, which turns what a player types into a verb and its words.
// - [p/nym-warren001/scene/v1](/p/nym-warren001/scene/v1$source): the scene a room describes itself with, and its drawing as pixel art.
// - [p/nym-warren001/templates/v1](/p/nym-warren001/templates/v1$source): ready-made room behaviour: `Door`, `ItemGate`, `Container`, `Riddle`, `Dialogue` and `Lock`.
// - [p/nym-warren001/mapsvg/v1](/p/nym-warren001/mapsvg/v1$source): the drawing of the map and of a player's journey.
// - [p/nym-warren001/kittest/v1](/p/nym-warren001/kittest/v1$source): transcript tests for the authors of rooms.
// - [r/nym-warren001/home](/r/nym-warren001/home$source): this page. It keeps nothing and only reads the world.
//
// ## For a reviewer
//
// - The world calls a room's stored function in `callRoom` in [world.gno](/r/nym-warren001/world/v1$source&file=world.gno), as `r.handle(cross(cur), ...)`, with a lock set, so that the room cannot call back into the world to change anything.
// - The reply is checked there before any of it is applied: `Validate` in [kit.gno](/p/nym-warren001/kit/v1$source&file=kit.gno) judges it against the world's own list of the room's exits and of the items the player named.
// - A caller is known by the call stack, never by an argument: `user` in world.gno takes the player from `cur.Previous()` and requires a call made directly by a wallet, and `Check` in kit.gno makes a room refuse a caller that is not a Warren world.
// - Listing a room with code, moving the spawn and naming a successor belong to the world's admin key, until a policy realm accepts governance. The world's [changelog](/r/nym-warren001/world/v1:changelog) lists the latest of these acts.
// - The attack suite is in the repository, under [gno/r/nym-warren001/attacks](https://github.com/OoJae/warren/tree/HEAD/gno/r/nym-warren001/attacks): hostile rooms, and tests that play each one against the world and assert the exact outcome.
// - [REVIEW.md](https://github.com/OoJae/warren/blob/HEAD/REVIEW.md) in [the repository](https://github.com/OoJae/warren) is written for a review of this code.
//
// ## For agents
//
// - The world's own page is large, because it carries its pictures inline. Read the world through its JSON reads instead: send each expression below to the chain's RPC node as a `vm/qeval` query, as `gnokey query vm/qeval -remote <rpc> -data '<expression>'` does.
// - `gno.land/r/nym-warren001/world/v1.WorldJSON()` is the world at a glance: the spawn, who governs, the counts and the block height.
// - `gno.land/r/nym-warren001/world/v1.RoomJSON("threshold")` is a room, by slug or path: its title, owner, exits, who is there and what was said. `gno.land/r/nym-warren001/world/v1.PlayerJSON("name")` is a player, by name or address: where they are and what they carry.
