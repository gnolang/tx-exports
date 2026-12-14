// Package lightwell is the Lightwell, where a shaft of starlight writes a page for a reader who holds clear glass in it.
package lightwell

import (
	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// The rooms whose items the Lightwell trusts. The world stamps every item
// with the path of the room that minted it, and no room can forge that
// stamp, so a look-alike made anywhere else does not count.
const (
	archive = "gno.land/r/nym-warren001/rooms/archive/v1" // the reader's card
	glass   = "gno.land/r/nym-warren001/rooms/glass/v1"   // the glass shard
	tinker  = "gno.land/r/nym-warren001/rooms/tinker/v1"  // the brass lens
	// testOwner owns the room under gno test only (see owner): the key the
	// launch rooms are deployed with. If you copy this room, put your own
	// address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// carving is cut round the reading desk: the whole of the puzzle.
	carving = "Carved round the edge of the desk: WHAT THE LIGHT CARRIES, GLASS WILL SHOW."
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Lightwell",
		Blurb: "A round well of pale stone rises to a slit of sky far above, and a single shaft of starlight falls " +
			"straight down onto a reading desk, where a page lies blank. Words are carved round the edge of the desk. " +
			"A stair winds up the wall to the bindery.",
		Scene: "bg=stars;floor=stone;prop=crystal@4,1;prop=c2:crystal@7,1;prop=table@5,3;prop=page:book.open@6,3;" +
			"prop=chair@5,4;light=candle@2,5;light=c2l:candle@9,5;prop=plant@0,6;prop=p2:plant@11,6",
		Verbs: "hold,read",
	}, nil, handle)
}

// owner is whoever deploys this realm. gno test has no signer, and the
// world refuses the empty address, so under test the room is testOwner's.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

// handle answers every command the world does not. Only the world can call
// it, and kit.Check refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	switch ctx.Verb {
	case "hold", "use", "raise", "lift", "put", "place", "show", "shine", "tilt":
		// The glass is whatever lens or shard the command names; the world
		// matched it against what the player carries (ctx.Items). "lens"
		// names every lens the player holds, so true glass is looked for
		// first: a look-alike carried beside it must not hide it.
		held, ok := ctx.NamedFrom(tinker, "lens")
		if !ok {
			held, ok = ctx.NamedFrom(glass, "shard")
		}
		if !ok {
			held, ok = ctx.Named("lens")
		}
		if !ok {
			held, ok = ctx.Named("shard")
		}
		if !ok {
			if ctx.Mentions("lens", "shard", "glass", "prism") {
				return kit.Say("You carry nothing like that.")
			}
			if ctx.Mentions("light", "beam", "shaft", "starlight", "page", "hand", "hands") {
				return kit.Say("The starlight falls white on your hand, and on the page, and shows nothing. " + carving)
			}
			break
		}
		if !(held.Kind == "lens" && held.Issuer == tinker) && !(held.Kind == "shard" && held.Issuer == glass) {
			return kit.Say("You hold up your " + held.Name + ", but it only blurs the light: it is not true glass. " +
				"A lens ground at the tinker's would split it, or a shard from the Glass Room.")
		}
		if ctx.HasFlag("page") {
			return kit.Say("Colours spill across the desk again. Your page is written already: take it up the stair to the bindery.")
		}
		if !ctx.Has(archive, "card") && !ctx.Has(glass, "shard") {
			return kit.Say("The light splits into colours, but the page stays blank. It writes only for a reader: " +
				"one the Archivist has given a card, or one the Glass Room has given a shard.")
		}
		return kit.Say("You hold the "+held.Name+" in the shaft of starlight. It splits into colours that spill across the desk, "+
			"and where they fall the blank page fills with writing, in a small neat hand:",
			"\"Gone up to the bindery, to bind the index. Bring a page. The Astronomer, and T.\"",
			"You take up the page of starlight.").
			Echo(ctx.Name+" holds glass in the starlight. Colours spill across the desk, and the blank page fills with writing.").
			Give("page", "page of starlight", "Written in starlight for "+ctx.Name+" at the lightwell.").
			Set("page", "1").
			Solve()
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("carving", "words", "desk", "edge") {
			return kit.Say(carving)
		}
		if ctx.Mentions("page", "book") {
			return kit.Say("A blank page on the reading desk, lit white by the starlight. Whatever the light carries, it does not show by itself.")
		}
		if ctx.Mentions("light", "beam", "shaft", "starlight", "sky", "slit") {
			return kit.Say("A single shaft of starlight, white and steady, from the slit of sky far above. " +
				"Starlight is every colour at once; to plain eyes it is only white.")
		}
		if ctx.Mentions("crystal", "crystals", "wall", "walls", "stair", "stairs") {
			return kit.Say("Pale stone, and crystals dark in it. The stair spirals up the wall to the bindery.")
		}
	}
	return kit.Unknown(ctx)
}
