// Package westwing is a wing of the Portal Hall where builders can open more portals into their rooms.
package westwing

// Why the wing has code. A room with neither a handler nor a describe func
// is listed the moment it registers. But in such a room only "go cellar"
// walks through a portal: a bare "cellar" or "enter cellar" works in the
// Portal Hall because the hall's own code reads it, and a room without
// code answers `"cellar" is not a command here`. So the wing has a
// handler, and like every room with code it waits unlisted until a steward
// has read it and listed it (one stewards.Propose("list", ...) naming its
// path).
//
// It does not declare go, so "go cellar" and every compass move are the
// world's own and run none of the wing's code; the handler runs only for
// read, enter, step, touch, a word typed alone, and examine of what is not
// an item. Nobody hears a portal hum here, which also spares the traveller
// the bytes of an echo in the room's log.
//
// Being open is the world's business: the wing's owner opens it once
// (world.SetOpen) after digging it in from the hall; from then on
// world.Dig lets each builder who does not own it dig one portal from it,
// into a listed room of their own. The world counts exits by who dug them,
// room by room, so a builder may hold one portal in the hall and one in
// each wing. The room keeps nothing of its own: no state, no items.

import (
	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// back is the wing's exit into the Portal Hall: the hall's owner digs
// Dig("portalhall", "west", "gno.land/r/nym-warren001/rooms/westwing/v1", "east").
// The signpost names the wing by its path (ctx.Room), never by a slug: a
// slug goes to whichever room registers first, and a wing deployed after
// another room took "westwing" would be "westwing-2", so a signpost that
// said "westwing" would send builders to dig from someone else's room.
const back = "east"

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
		Title: "The Portal Hall, West Wing",
		Blurb: "A garden wing off the Portal Hall, walled in clipped hedge and floored with moss, its portal arches standing among the ferns. " +
			"Builders open portals here too, and a signpost by the well explains how. The hall is back to the east.",
		// Portals on the back wall at x = 2, 4, 7, 9, between the arches the
		// world draws for the first four named exits; the floor clear of
		// the twelve cells an exit can claim.
		Scene: "bg=hedge;floor=moss;light=torch@0,0;prop=p1:portal@2,0;prop=p2:portal@4,0;prop=p3:portal.active@7,0;" +
			"prop=p4:portal@9,0;light=t2:torch@11,0;prop=well@3,3;prop=signpost@6,3;prop=plant@8,3;prop=frog@4,5;" +
			"light=lantern@9,5;prop=mushroom@1,6;prop=p5:plant@11,6",
		Verbs: "read,enter,touch",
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
	// "cellar", "enter cellar", "step through the cellar portal": through
	// that portal; "hall" or "enter hall": back to the Portal Hall.
	if ctx.Verb == "enter" || ctx.Verb == "step" || len(ctx.Args) == 0 && ctx.Verb != "read" && ctx.Verb != "touch" {
		if exit := portalIn(ctx.Exits, ctx.Verb, ctx.Args); exit != "" {
			return kit.Say().Go(exit)
		}
	}
	switch ctx.Verb {
	case "read":
		if len(ctx.Args) == 0 || ctx.Mentions("signpost", "sign", "post", "lettering") {
			return kit.Say(signpost(ctx.Room)...).Then(portals(ctx.Exits))
		}
	case "enter", "step":
		if ctx.Mentions("portal", "portals", "arch", "through") {
			return kit.Say("Open portals are exits: type @exits to see where each one leads, then go <its name> (or enter <its name>, or the name alone).")
		}
	case "touch", "examine":
		switch {
		case ctx.Verb == "examine" && ctx.Mentions("signpost", "sign", "post"):
			return kit.Say(signpost(ctx.Room)...).Then(portals(ctx.Exits))
		case ctx.Mentions("portal", "portals", "arch", "arches"):
			return kit.Say("The arch is cool as glass and hums under your hand. It opens only where a builder has dug a way through.")
		case ctx.Mentions("well"):
			return kit.Say("An old well, its water still. Coins glint at the bottom, wishes for portals that opened.")
		case ctx.Mentions("plant", "plants", "fern", "ferns", "hedge", "mushroom", "frog"):
			return kit.Say("Ferns and clipped hedge, a ring of mushrooms, and a frog that watches the arches as if one might open onto a pond.")
		}
	}
	return kit.Unknown(ctx) // the world answers: "Read what?", "You see nothing special.", ...
}

// signpost is the how-to for the wing at path (ctx.Room): with the count
// below, one reply within kit.MaxLines lines of at most kit.MaxLineLen
// bytes (the test checks, for paths far longer than this one). A function,
// not a package variable, so that it is code, not stored state.
func signpost(path string) []string {
	return []string{
		"The signpost's arms all point at the arches. Its lettering is small and exact:",
		"OPEN A PORTAL HERE. This is the Portal Hall's west wing. Any builder may open one portal from it into a listed room of their own: " +
			"one here, one in the east wing and one in the hall itself.",
		"With your main key and -max-deposit 1000000ugnot, call Dig on gno.land/r/nym-warren001/world/v1 with four words: " +
			"this wing's path, your portal's one-word name, your room's path or slug, and the way back:",
		`Dig("` + path + `", "cellar", "gno.land/r/you/cellar/v1", "out")`,
		`Players step through with go cellar, enter cellar, or the name alone. To move your portal, Undig("` + path + `", "cellar") and dig again. ` +
			`The wing's owner may close any portal.`,
		"How to build a room and have it listed is on the signpost in the hall, east of here.",
	}
}

// portalIn returns the exit a command names: verb itself, typed alone
// ("cellar"), or else the first of args that is one ("enter the cellar
// portal"). A portal is any exit but the way back; "hall" names the way
// back. "" if none.
func portalIn(exits []string, verb string, args []string) string {
	hall := false
	for _, e := range exits {
		if e == back {
			hall = true
			continue
		}
		if e == verb && len(args) == 0 {
			return e
		}
		for _, a := range args {
			if a == e {
				return e
			}
		}
	}
	if hall && (verb == "hall" && len(args) == 0 || verb != "hall" && hasWord(args, "hall")) {
		return back
	}
	return ""
}

// portals counts the portals open: every exit but the way back.
func portals(exits []string) string {
	n := 0
	for _, e := range exits {
		if e != back {
			n++
		}
	}
	switch n {
	case 0:
		return "Below, in chalk: no portal is open in this wing yet. Be the first."
	case 1:
		return "Below, in chalk: one portal is open in this wing. @exits shows where it leads."
	}
	return "Below, in chalk: " + number(n) + " portals are open in this wing. @exits shows where each one leads."
}

// number spells out a count of portals (a room has at most 12 exits).
func number(n int) string {
	switch n {
	case 2:
		return "two"
	case 3:
		return "three"
	case 4:
		return "four"
	case 5:
		return "five"
	case 6:
		return "six"
	case 7:
		return "seven"
	case 8:
		return "eight"
	case 9:
		return "nine"
	case 10:
		return "ten"
	case 11:
		return "eleven"
	}
	return "twelve"
}

func hasWord(xs []string, w string) bool {
	for _, x := range xs {
		if x == w {
			return true
		}
	}
	return false
}
