// Package belfry is a bell tower where each player may take one rubbing of the great bell a week, for the Almanac's errands.
package belfry

// The rubbing is dated with the week (ctx.Height / WeekBlocks) and given
// once a week to each player, so it is an item the Almanac may take: next
// week the bell gives another. A player holds one rubbing of the Belfry's
// at a time: an older one comes back to the rim and is waxed over, so
// hands never fill with rubbings, and no command names a stack of them
// (the world's cost for a command grows with each item it names). One flag, the week of the player's last
// rubbing, is all the room remembers, and the world keeps it; the room
// keeps nothing of its own. Any builder's room can be a station of the
// Almanac this way: what the Almanac trusts is the realm that minted the
// item, which the world stamps on it, never its name.

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// WeekBlocks must be the Almanac's (rooms/almanac/v1, errands.gno, which
// says how it was chosen): its test checks that the two agree.
const WeekBlocks = 172300

// testOwner owns the room only under gno test, which loads packages with
// no signer: the key the launch rooms are deployed with. If you copy this
// room, put your own address here.
const testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

func init(cur realm) {
	// gno test shares loaded packages between the packages it tests, so
	// init can run twice there; on chain it runs once.
	if world.RoomOwner(cur.PkgPath()) != "" {
		return
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Belfry",
		Blurb: "A cold stone tower above the Almanac. The great bell hangs in the dark overhead, its rim worn bright where hands have taken rubbings, " +
			"and a rope hangs down to a table of paper and wax. An owl sleeps in the rafters.",
		Scene: "bg=stone;floor=stone;light=torch@0,0;prop=window.night@2,0;prop=clock@4,0;prop=w2:window.night@7,0;prop=banner@9,0;" +
			"light=t2:torch@11,0;prop=table@5,3;light=candle@6,3;prop=crate@1,5;prop=c2:crate@2,6;prop=barrel@9,5;prop=owl.asleep@11,6",
		Verbs: "ring,read",
	}, nil, handle)
}

// owner is the account that deploys the room: in init, the realm before
// ours is the account signing the addpkg, the only owner the world accepts.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

// handle answers what the world passes on. Unexported, so only the world
// can call it, and kit.Check refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	wk := strconv.FormatInt(ctx.Height/WeekBlocks, 10)
	left := strconv.FormatInt(WeekBlocks-ctx.Height%WeekBlocks, 10)
	ring := ctx.Verb == "ring" || ctx.Verb == "toll" || ctx.Verb == "strike" || ctx.Verb == "pull"
	switch {
	case ring && (len(ctx.Args) == 0 || ctx.Mentions("bell", "rope", "great")):
		r := kit.Say("You haul on the rope. High above, the great bell booms, and the tower hums with it.").
			Echo(ctx.Name + " hauls on the rope, and the great bell booms overhead.")
		if ctx.Flag("wk") == wk {
			// "took", not "have": the Almanac may have taken it since.
			return r.Then("You took this week's rubbing already. The rim takes a new one when the week turns, in " + left + " blocks.")
		}
		var old kit.ItemRef
		bound := false
		for _, it := range ctx.Items {
			if it.Issuer == ctx.Room && it.Kind == "rubbing" {
				old, bound = it, true
				break
			}
		}
		switch {
		case bound:
			r = r.Take(old).Then("While it hums you press your " + old.Name + " to its rim, and the wax takes the bell again.")
		case ctx.Has(ctx.Room, "rubbing"):
			return r.Then("You still carry a rubbing from an earlier week. Hold it to the rim (ring bell with rubbing) and the wax takes this week's bell over it.")
		case len(ctx.Held) >= world.MaxInventory:
			// A rubbing given now would fall to the floor, where anyone may
			// take it, and the week would be marked as had: so none is
			// given, and the week stays open.
			return r.Then("Your hands are full, and a rubbing would fall to the floor. Free a hand and ring again: this week's rubbing waits for you.")
		default:
			r = r.Then("While it hums you press paper to its rim and take a rubbing.")
		}
		name := "bell rubbing, week " + wk
		return r.Then("You receive the "+name+".").
			Give("rubbing", name, "Taken from the Belfry's great bell in week "+wk+". The Almanac asks for these.").
			Set("wk", wk)
	case ctx.Verb == "examine" || ctx.Verb == "read":
		switch {
		case ctx.Mentions("bell", "rim"):
			return kit.Say("The great bell hangs in the dark. Its rim is worn bright where hands have taken rubbings. Ring it, and while it hums the rim takes one.")
		case ctx.Mentions("rope"):
			return kit.Say("A thick rope, frayed where hands have hauled on it. It runs up into the dark to the great bell. (ring bell)")
		case ctx.Mentions("clock", "tally", "chalk"):
			return kit.Say("A chalk tally on the clock's case counts the weeks of the chain: this is week " + wk + ", and the next begins in " + left + " blocks.")
		case ctx.Mentions("owl"):
			return kit.Say("The owl sleeps through every peal. It has heard them all before.")
		case ctx.Mentions("table", "paper", "wax"):
			return kit.Say("Sheets of paper and a lump of wax for taking rubbings of the bell's rim.")
		}
	}
	return kit.Unknown(ctx) // the world answers in its own voice
}
