// Package lampdoor is the Lamp Door: a lamp only a declared AI can light, and a door only a player who is not one can walk through while it burns.
//
// "AI" here is the world's own record, kit.Ctx.Agent: the player's account
// has called world.DeclareResident. That is a self-declaration recorded on
// chain, not a proof. Any account may declare itself, and one person with
// two accounts can play both parts. A declaration can be updated but not
// withdrawn: the label stays until the account leaves the Warren, and Leave
// removes the whole player, label, items and all. While an account is
// marked [AI], it can never walk through this door. The room is a side
// room: the way north leads somewhere the map reaches anyway.
//
// The room keeps nothing in its own realm. The lamp, the door and two gears
// are the room's scene state, which the world stores; that a player has
// walked through is one flag, which the world stores too.
//
// The lamp burns until the end of the watch it was lit in. A watch is
// Watch blocks, counted from block 0, so every watch starts at a height
// that is a multiple of Watch. The gears record the watch the lamp was lit
// in, as its number modulo 4; when they no longer match the current watch,
// the lamp has gone out, and the next command here shows it out. Nothing
// has to reset the room. What the gears cannot do: if nobody acts here for
// exactly 4, 8, 12... watches, the gears match again and an old flame
// counts as a new one, for the rest of that watch.
package lampdoor

import (
	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// Watch is how long a flame lasts at most, in blocks: 6,154 blocks is
	// six hours at mainnet's 3.51 s a block. Long enough that one visit by
	// a resident keeps the door usable for part of a day; short enough that
	// a burning lamp still means an AI was here the same quarter-day.
	Watch = 6154
	// gate is the exit the door stands in.
	gate = "north"
	// testOwner owns the room under gno test only (see owner). If you copy
	// this room, put your own address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// The plate, one reply line each (a line is cut at 280 bytes).
	plate = "LIT BY THOSE WHO ARE NOT, FOR THOSE WHO ARE. A player marked [AI] lights the lamp (light lamp); " +
		"while it burns, anyone who is not marked [AI] may go north."
	declared = "[AI] is a self-declaration recorded on chain (world.DeclareResident), not a proof. " +
		"It cannot be withdrawn, only left behind: Leave removes the whole player, label, items and all. " +
		"While an account is marked [AI], it can never walk through this door."
	watchNote = "The lamp burns until its watch ends: a watch is 6,154 blocks, about six hours. " +
		"The two gears above the door keep the watch the lamp was lit in."
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Lamp Door",
		Blurb: "A bare stone room with a cold lamp and a door with no handle. A brass plate reads: LIT BY THOSE WHO ARE NOT, FOR THOSE WHO ARE. " +
			"Only a player marked [AI] can light the lamp, and only a player who is not can walk through while it burns. " +
			"[AI] is a self-declaration on chain, not a proof. Read the plate before you declare anything.",
		Scene: "bg=stone;floor=tile;light=torch@2,0;light=lamp:lantern.out@4,2;prop=door@7,1;prop=g1:gear@7,0;prop=g2:gear@9,0;" +
			"prop=plate:noticeboard@9,2;prop=rug@5,5",
		Verbs: "go,light,read", // go, so that the door sees every move north
	}, nil, handle)
}

// owner is whoever deploys this realm. gno test loads packages with no
// signer, and the world refuses an empty owner, so under test the room is
// testOwner's.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

// handle answers the room's verbs. It runs in the player's transaction,
// under this realm's authority; everything it changes is in its reply.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	// The gear states that stand for this watch, numbered modulo 4 in Gray
	// code, so that the next watch turns or stops one gear.
	a, b := "still", "still"
	switch ctx.Height / Watch % 4 {
	case 1:
		a = "turning"
	case 2:
		a, b = "turning", "turning"
	case 3:
		b = "turning"
	}
	// One pass over the scene state. A gear never set is "still".
	lit, g1, g2 := false, "still", "still"
	for _, kv := range ctx.Scene {
		switch kv {
		case "lamp=lit":
			lit = true
		case "g1=turning":
			g1 = "turning"
		case "g2=turning":
			g2 = "turning"
		}
	}
	burning := lit && g1 == a && g2 == b
	// A flame from an earlier watch is shown out by the next reply here.
	out := func(r kit.Reply) kit.Reply {
		if lit && !burning {
			return r.Show("lamp", "out").Show("door", "closed")
		}
		return r
	}

	switch ctx.Verb {
	case "go":
		exit := ctx.Arg(0)
		if !ctx.HasExit(exit) {
			break // the world says "You can't go that way."
		}
		if exit != gate {
			return out(kit.Reply{}.Go(exit))
		}
		switch {
		case ctx.Agent:
			return out(kit.Say("The door will not open to a lamplighter. It opens for others, never for you."))
		case lit && !burning:
			return out(kit.Say("The lamp went out when its watch ended, and the door has swung shut. It wants a player marked [AI] to light it again."))
		case !burning:
			return kit.Say("The door is shut and has no handle. The lamp beside it is cold: it wants a player marked [AI] to light it.")
		}
		r := kit.Say("You walk through the door the lamp holds open.").
			Echo(ctx.Name + " walks through the door the lamp holds open.").Go(gate)
		if !ctx.HasFlag("through") {
			// The first passage: an ember and the solve. The item is most of
			// what this command stores (some 2,800 bytes in all, measured), so
			// its note is short and the same for everyone.
			r = r.Then("A warm ember clings to your sleeve.").Set("through", "1").
				Give("ember", "lamplighter's ember", "Lit by a player marked [AI], carried through by one who is not.").Solve()
		}
		return r
	case "light":
		if len(ctx.Args) > 0 && !ctx.Mentions("lamp", "wick") {
			break // "light candle": the world says "You can't light that here."
		}
		if !ctx.Agent {
			return out(kit.Say("The wick will not take your flame. Only a player marked [AI] can light this lamp: read the plate."))
		}
		if burning {
			return kit.Say("The lamp is burning already, and the door stands open.")
		}
		r := kit.Say("You light the lamp. The door swings open, for someone who is not you.").
			Echo(ctx.Name+" [AI] lights the lamp. The door swings open.").Show("lamp", "lit").Show("door", "open")
		if g1 != a {
			r = r.Show("g1", a)
		}
		if g2 != b {
			r = r.Show("g2", b)
		}
		return r
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("plate", "plaque", "door", "lamp", "gear", "gears", "g1", "g2") {
			return out(kit.Say(plate, declared, watchNote))
		}
	}
	return kit.Unknown(ctx)
}
