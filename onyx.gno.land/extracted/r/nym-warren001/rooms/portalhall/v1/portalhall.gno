// Package portalhall is the Warren's portal hall, south of the Threshold:
// the room builders open their portals from. A signpost says how, with the
// world's real function names, and counts the portals already open.
//
// Being open is the world's business, not the room's. The hall's owner
// opens it once (world.SetOpen) after digging it in; from then on world.Dig
// lets each builder who does not own it dig one exit from it, into a listed
// room of their own (the world counts exits by who dug them). So the room's
// code is only words: no state, no items, nothing for a visitor to pay for,
// but for one line. The hall declares go, so the world asks it about every
// way out, and a portal hums for the others in the hall as someone steps
// through (kit.Reply.Echo, kept in the room's log at the traveller's
// deposit); the way back north makes no sound.
//
// It has no describe func. One could print the portal count on every look,
// but it would run the hall's code on every look and arrival, in the
// visitor's transaction: measured on gnodev, +1.4M gas a look (9.4M to
// 10.8M) and +1.0M to walk in. So the signpost counts instead, and a look
// here runs none of the hall's code.
package portalhall

import (
	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// scene: a hall open to the stars. Its own portals stand on the back wall
// at x = 2, 4, 7, 9, so the arches the world draws for the first four
// named exits (at x = 1, 3, 8, 10) fall between them, and the north
// doorway (x = 5 and 6) is the way back to the Threshold. The next portals
// take the exit cells of the floor (west, east, the ladder's and the
// trapdoor's, south), and past twelve the last arch reads "+N more".
// Crystals, lanterns, a doormat, the signpost, three floor portals and two
// stone rabbits fill the floor, clear of the twelve cells an exit can claim.
const scene = "bg=stars;floor=tile;light=torch@0,0;prop=p1:portal.active@2,0;prop=p2:portal@4,0;prop=p3:portal@7,0;" +
	"prop=p4:portal.active@9,0;light=t2:torch@11,0;prop=rug@5,1;prop=r2:rug@6,1;prop=crystal.glow@0,2;" +
	"prop=c2:crystal@11,2;light=lantern@3,2;light=l2:lantern@8,2;prop=signpost@5,3;prop=c3:crystal@2,4;" +
	"prop=c4:crystal.glow@9,4;prop=p5:portal@2,6;prop=p6:portal.active@6,5;prop=p7:portal@9,6;" +
	"prop=statue@0,6;prop=s2:statue@11,6"

func init(cur realm) {
	// gno test shares loaded packages between the packages it tests: once
	// another package's test has imported this room, init runs again for its
	// own tests and finds it registered. On chain init runs once.
	if world.RoomOwner(cur.PkgPath()) != "" {
		return
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur), // the deployer
		Title: "The Portal Hall",
		Blurb: "A tall hall open to the stars, its walls ringed with portals, some humming with light, some dark. " +
			"Builders open ways from here into the rooms they have made, and a signpost in the middle explains how. " +
			"The Threshold is back to the north.",
		Scene: scene,
		// go, so that the hall sees every way out and can make a portal
		// hum; help lists only the verbs that are not the world's.
		Verbs: "go,read,touch",
	}, nil, handle)
}

// testOwner owns the room only under gno test, which loads packages with no
// signer (on chain there is always one): the key the launch rooms are
// deployed with. If you copy this room, put your own address here.
const testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

// owner is the account that deploys the room. In init, the realm before
// ours is the account signing the transaction that adds the package, the
// only owner the world accepts. gno test has no signer and the world
// refuses the empty address, so tests (this package's, and any that import
// it) get testOwner.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

// handle answers the commands the world leaves to the room. Unexported, so
// only the world can call it; the kit guard refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	// "enter cellar", "step through the cellar portal" and a bare "cellar"
	// are going through it. The world passes on verbs it does not know.
	if ctx.Verb == "enter" || ctx.Verb == "step" || len(ctx.Args) == 0 && ctx.Verb != "read" && ctx.Verb != "touch" {
		if exit := portalIn(ctx.Exits, ctx.Verb, ctx.Args); exit != "" {
			ctx.Verb, ctx.Args = "go", []string{exit}
		}
	}
	switch ctx.Verb {
	case "go":
		exit := ctx.Arg(0)
		if !ctx.HasExit(exit) {
			break // "You can't go that way."
		}
		r := kit.Say().Go(exit)
		if exit != "north" {
			r = r.Echo("The " + exit + " portal flares and hums, and " + ctx.Name + " steps through it.")
		}
		return r
	case "read":
		if len(ctx.Args) == 0 || ctx.Mentions("signpost", "sign", "post", "lettering") {
			return kit.Say(signpost()...).Then(portals(ctx.Exits))
		}
	case "enter", "step":
		if ctx.Mentions("portal", "portals", "arch", "through") {
			return kit.Say("Open portals are exits: type @exits to see where each one leads, then go <its name> (or enter <its name>).")
		}
	case "touch", "examine":
		// examine reaches the room only for things that are not items.
		switch {
		case ctx.Verb == "examine" && ctx.Mentions("signpost", "sign", "post"):
			return kit.Say(signpost()...).Then(portals(ctx.Exits))
		case ctx.Mentions("portal", "portals", "arch", "arches"):
			return kit.Say("The portal's surface is cool as glass and hums under your hand. " +
				"It opens only where a builder has dug a way through.")
		case ctx.Mentions("crystal", "crystals"):
			return kit.Say("Crystals grow up through the floor tiles, brightest where the portals hum.")
		case ctx.Mentions("statue", "statues", "rabbit", "rabbits"):
			return kit.Say("Two stone rabbits guard the far corners, ears high, watching the arches.")
		}
	}
	return kit.Unknown(ctx) // the world answers: "Read what?", "You see nothing special.", ...
}

// signpost is the how-to. With the count below it is one reply, within
// kit.MaxLines lines of at most kit.MaxLineLen bytes (the test checks). A
// function, not a package variable: a variable's value is stored in the
// realm at the deployer's deposit (as a variable, this text stored 1.4 KB
// more), and code is not.
func signpost() []string {
	return []string{
		"The signpost's arms point every way at once. Its lettering is small and exact:",
		"OPEN A PORTAL. Any builder may open one portal from this hall, into a room of their own.",
		"1. Build your room: a realm that registers itself from its init with world.RegisterRoom. " +
			"The Warden, in the commons north of the Threshold, will talk you through it.",
		"2. Deploy it with gnokey addpkg (a small room: about 50M gas and 2 GNOT of deposit). A room with code " +
			"(a handler or a describe func) waits unlisted until the stewards have read it and listed it: " +
			"see gno.land/r/nym-warren001/stewards/v1. Nobody can dig into an unlisted room.",
		`3. With your main key and -max-deposit 1000000ugnot, call Dig on gno.land/r/nym-warren001/world/v1 ` +
			`with four words: portalhall, your portal's one-word name, your room's path or slug, and the way back. ` +
			`Dig("portalhall", "cellar", "gno.land/r/you/cellar/v1", "out")`,
		`Players step through with go cellar (or enter cellar), and the others in the hall see the portal flare. To move your portal, Undig("portalhall", "cellar") and dig again. ` +
			`The hall's owner may close any portal.`,
	}
}

// portalIn returns the portal a command names: verb itself, typed alone
// ("cellar"), or else the first of args that is one ("enter the cellar
// portal"). A portal is any exit but the way back north. "" if none.
func portalIn(exits []string, verb string, args []string) string {
	for _, e := range exits {
		if e == "north" {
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
	return ""
}

// portals counts the portals open, from the exits the world says the hall
// has: every exit but the way back north is a portal.
func portals(exits []string) string {
	n := 0
	for _, e := range exits {
		if e != "north" {
			n++
		}
	}
	switch n {
	case 0:
		return "Below, in chalk: no portal is open yet. Be the first."
	case 1:
		return "Below, in chalk: one portal is open. @exits shows where it leads."
	}
	return "Below, in chalk: " + number(n) + " portals are open. @exits shows where each one leads."
}

// number spells out a count of portals (a room has at most 12 exits). A
// switch is code, which costs nothing to load; a table would be a stored
// object to read.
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
