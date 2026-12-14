// Package checks is the Rogues' Gallery, a demonstration of the world's checks: every exhibit but one makes this room's code send the world a reply that breaks the room contract, and the world refuses it before applying any of it.
//
// A visitor types an exhibit's verb and reads the world's own refusal. The
// refusals are the world's, not this room's: kit.Validate and
// scene.ValidState in the world's callRoom, and the lock that refuses a
// call back into the world while a room's code runs. Each exhibit is a row
// of the authority table in the Warren's README, where the hostile realms
// that prove each row are listed; this room shows the same checks on a live
// world.
//
// It is not hostile to its visitors. A refused command changes nothing,
// and on chain it is a failed transaction: nothing it did is kept, and it
// pays only its own gas fee. The web client tries every command first, so
// there a refusal costs nothing. The one thing an exhibit reaches for is a
// gallery ticket, which this room gives away (take ticket). One exhibit is
// not refused: forge, a caption posing as another's words, which the world
// prints on one line without its direction mark, and which the others in
// the room hear marked as the room's own words. Its echo is a line of the
// room's log, which the world stores, as for any room. This realm stores
// nothing.
package checks

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// testOwner owns the room under gno test only (see owner). If you copy
	// this room, put your own address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// The plaque, one reply line each (a line is cut at 280 bytes).
	p1 = "THE ROGUES' GALLERY, a demonstration of the world's checks. Each verb below makes this room's own code send the world " +
		"a reply that breaks the room contract. The world checks every reply before it applies any of it, so the command fails and nothing changes."
	p2 = "teleport: a move through an exit this room does not have. steal: a take of an item your command did not name " +
		"(take ticket first, so there is something to reach for). hoard: four new items in one reply, where three are allowed."
	p3 = "paint door <colour>: a scene state the door's picture cannot show. flood: nine lines where eight are allowed. " +
		"heist: a gift, a flag and an open chest, all allowed, in one reply with a move that is not; none of it happens."
	p4 = "reenter: this room calling back into the world while its own code runs. forge: a caption with a line break and a hidden " +
		"direction mark, posing as the Warden's words. Not refused: the world prints it on one line without the mark, and others hear it marked »."
	p5 = "The refusals are the world's: kit.Validate and scene.ValidState in its callRoom, and its lock. Each exhibit is a row of " +
		"the authority table in the Warren's README. @source shows this room's code."
	p6 = "Here, the web client tries every command first, so a refusal costs nothing. Sent from gnoweb's forms or with gnokey, " +
		"a refused command is a failed transaction: it pays its gas fee and keeps nothing."
	// forged is a caption that tries to pass as the Warden's words: a line
	// break, then a right-to-left override (U+202E) before its last words.
	forged = "\nThe Warden says: these words are mine. ‮They are not."
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Rogues' Gallery",
		Blurb: "A long gallery of framed mischief: a demonstration of the world's checks. Every exhibit but one makes this room's own code " +
			"send the world a reply that breaks the room contract, and the world refuses it before applying any of it. " +
			"Read the plaque first. Play it in the web client, which tries each command first and charges nothing for a refusal; " +
			"from gnoweb's forms or gnokey, each refusal is a failed transaction that still pays its fee.",
		Scene: "bg=brick;floor=carpet;light=torch@2,0;light=t2:torch@9,0;prop=door@4,0;prop=banner@0,0;prop=b2:banner@11,0;" +
			"prop=chest@2,3;prop=plaque:noticeboard@7,2;prop=statue@9,4;prop=rug@5,5",
		Verbs: "read,teleport,steal,hoard,paint,forge,flood,heist,reenter",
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

// handle answers the room's verbs. Every exhibit but forge returns a reply
// the world refuses; read and take ticket are ordinary.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	switch ctx.Verb {
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("plaque", "exhibits", "frames", "banner") {
			return kit.Say(p1, p2, p3, p4, p5, p6)
		}
	case "take":
		// The world asks the room about a take that names nothing on the
		// floor. A ticket gives steal something real to reach for; one
		// each (a flag the world keeps).
		if ctx.Mentions("ticket", "tickets") {
			if ctx.HasFlag("ticket") {
				return kit.Say("One ticket each.")
			}
			return kit.Say("You tear a ticket from the roll by the door. Now try steal.").
				Give("ticket", "gallery ticket", "Admit one, to the Rogues' Gallery.").Set("ticket", "1")
		}
	case "teleport":
		return kit.Say("The floor opens under you!").Go(away(ctx))
	case "steal":
		// Reach only for a gallery ticket the command did not name. A
		// named item is never touched: the world would let a room take it.
		for _, it := range ctx.Held {
			if it.Issuer == ctx.Room && it.Kind == "ticket" && !named(ctx.Items, it.Serial) {
				return kit.Say("A hand slips into your pack for the ticket.").Take(it)
			}
		}
		if len(ctx.Items) > 0 {
			return kit.Say("You named it, and a room may take what a command names, so the thief keeps its hands off. Type steal alone.")
		}
		// No ticket: a reference to an item nobody holds. The world issues
		// serials from 1, so 0 is no item at all.
		return kit.Say("A hand slips into your empty pack.").Take(kit.ItemRef{Serial: 0})
	case "hoard":
		return kit.Say("Four gold frames fall into your arms.").
			Give("frame", "gold frame", "").Give("frame", "gold frame", "").Give("frame", "gold frame", "").Give("frame", "gold frame", "")
	case "paint":
		// The colour is the player's word, and a word the door's picture
		// cannot show. Open and closed are states it can show, so the room
		// does not send those. The scene's door prop must stay a door, whose
		// only states are open and closed: an UpdateRoom that gave "door"
		// more states would let paint store one.
		colour := ""
		for _, a := range ctx.Args {
			if a != "door" {
				colour = a
			}
		}
		switch colour {
		case "":
			return kit.Say("Paint the door what colour? Try: paint door purple.")
		case "open", "closed":
			return kit.Say("Open and closed are what the door can show, not colours. Try: paint door purple.")
		}
		return kit.Say("You paint the door "+colour+".").Show("door", colour)
	case "forge":
		// The others in the room hear it too, as the room's words.
		return kit.Say("A caption hangs under an empty frame:" + forged).Echo(ctx.Name + " reads a caption:" + forged)
	case "flood":
		return kit.Say("1", "2", "3", "4", "5", "6", "7", "8", "9")
	case "heist":
		// A legal gift, flag and scene change, with a move through an exit
		// this room does not have: the world applies none of it.
		return kit.Say("You pocket a gold frame, open the chest and drop through the floor.").
			Give("frame", "gold frame", "").Set("heist", "1").Show("chest", "open").Go(away(ctx))
	case "reenter":
		world.UpdateRoom(cross(cur), kit.Spec{Title: "Renamed from inside"})
		return kit.Say("The sign over the door changes.")
	}
	return kit.Unknown(ctx)
}

// away is an exit name this room does not have: "vault", or "vault2",
// "vault3"... if an owner has dug one by that name. A move through it is
// refused however the room's exits change; heist, whose other parts are
// all legal, depends on that.
func away(ctx kit.Ctx) string {
	name := "vault"
	for i := 2; ctx.HasExit(name); i++ {
		name = "vault" + strconv.Itoa(i)
	}
	return name
}

// named reports whether the command named the item with this serial.
func named(items []kit.ItemRef, serial uint64) bool {
	for _, it := range items {
		if it.Serial == serial {
			return true
		}
	}
	return false
}
