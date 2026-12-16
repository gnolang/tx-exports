// Package tinker is the Tinker's Workshop, one of the rooms Warren launches
// with and the second stop of the Star Chart quest (the library,
// rooms/library/v1, describes the whole of it).
//
// The lever puts the grinding wheel in gear, and whether it turns is the
// room's state, not a player's: the world keeps it as scene state and draws
// it in the room's picture, so when one player pulls the lever everyone
// sees the wheel spin, and anyone can stop it again. With the wheel turning
// and a silver feather from the library, a player can assemble a brass
// lens: the pass the library's ladder asks for. A player who has the
// feather throws the lever as part of the work if the wheel has stopped, so
// nobody can keep a lens from anyone by stopping the wheel over and over.
//
// The room is a plain switch over the verbs it knows, with no template: it
// keeps nothing of its own, so playing here costs visitors no storage
// deposit in this realm. What happens at the wheel is everyone's business:
// a pull of the lever and a lens made are told to the others in the room
// (kit.Reply.Echo; the world keeps each line in the room's log, at the
// deposit of the player who acted).
package tinker

import (
	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// library is the only room whose feathers are fine enough for star-glass.
// The world stamps every item with the room that minted it, and no room can
// forge that stamp, so a "silver feather" made anywhere else is refused.
const library = "gno.land/r/nym-warren001/rooms/library/v1"

// testOwner owns the room under gno test only (see owner): the key the
// launch rooms are deployed with. If you copy this room, put your own
// address here.
const testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

// plans are pinned up by the bench: the recipe, so that every step can be
// found by reading.
const plans = `Pinned by the bench, in chalky capitals: "LENSES. Lever down, so the wheel takes the drive. Grind the blank. ` +
	`Polish with a silver feather from the library, nothing coarser. Ring it in brass. (assemble lens) — T."`

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Tinker's Workshop",
		Blurb: "Pipes knock along the plank walls, and two great gears turn overhead, driven by the steam of a glass furnace. " +
			"Below them a lever stands beside a grinding wheel and an anvil, in a drift of sawdust and brass filings. " +
			"Plans for a lens are pinned up by the bench, a tall clock ticks in the corner, and stock is piled wherever it fits. " +
			"Whoever works here has stepped out and left the place to you.",
		// The lever and the grinding wheel start in their sprites' first
		// states (up, still); the great gears always turn. The world parses
		// this spec again for every scene change a reply makes, and the lever
		// changes two props, so each clause costs a pull some 2 x 80k gas on
		// chain. The workshop spends all 24 all the same, so that its floor
		// is a workshop's: furnace, wheel and anvil, the bench with its plans
		// pinned beside it, the glass bench, the toolbox, the clock and the
		// stock.
		Scene: "bg=wood;floor=sand;prop=pipe@0,0;prop=gear.turning@2,0;prop=cog:gear.turning@4,0;light=torch@7,0;" +
			"prop=p2:pipe@9,0;prop=window@11,0;prop=clock@3,1;prop=plans:map@7,2;prop=bench:table@8,2;light=lantern@9,2;" +
			"prop=stool:chair@10,2;prop=furnace:cauldron.bubbling@1,3;prop=lever@4,3;prop=wheel:gear@5,3;prop=anvil@6,3;" +
			"prop=glass:table@5,5;prop=chest@9,5;prop=b2:barrel@10,5;prop=crate@0,6;prop=barrel@1,6;prop=key@2,6;prop=c2:crate@11,6",
		Verbs: "pull,assemble,read",
	}, describe, handle)
}

// owner is whoever deploys this realm: in init, the realm before ours is the
// account signing the transaction that adds the package, the only owner the
// world accepts. On chain there is always a signer, and init runs once. gno
// test differs twice: it loads packages with no signer, and the world refuses
// the empty address, so tests (anyone's that import this room) get testOwner;
// and it shares loaded packages between the packages it tests, so once
// another package's test has imported this room, init runs again for this
// room's own tests and finds the room registered.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

func describe(cur realm, ctx kit.Ctx) string {
	kit.Check(ctx, cur)
	if ctx.State("wheel") == "turning" {
		return "The lever is down, and the grinding wheel by the anvil spins with the great gears."
	}
	return "The grinding wheel by the anvil is still, and the lever beside it is up."
}

// handle answers every command the world does not. It starts with the kit
// guard and is unexported: only the world, through the func it was handed
// at registration, can call it.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	turning := ctx.State("wheel") == "turning"
	if ctx.Verb == "use" && ctx.Mentions("feather", "wheel", "blank", "glass") {
		ctx.Verb, ctx.Args = "assemble", []string{"lens"} // the world passes on verbs it does not know
	}
	lever := ctx.Verb == "pull" || ctx.Verb == "push" || ctx.Verb == "use" || ctx.Verb == "lower" || ctx.Verb == "raise"
	switch {
	case lever && ctx.Mentions("lever"):
		// For everyone: the world checks each change against the scene spec
		// (a state the sprite lacks would abort the command). A plain pull
		// throws it the other way; "pull lever down" and "lower lever" mean
		// down whatever its state, so two players following the plans never
		// undo each other.
		down := !turning
		if ctx.Verb == "lower" || ctx.Mentions("down") {
			down = true
		} else if ctx.Verb == "raise" || ctx.Mentions("up") {
			down = false
		}
		switch {
		case down == turning && turning:
			return kit.Say("The lever is already down, and the grinding wheel spins with the great gears.")
		case down == turning:
			return kit.Say("The lever is already up, and the grinding wheel is still.")
		case down:
			return kit.Say("You haul the lever down. With a clank the grinding wheel catches the great gears' drive and begins to spin.").
				Echo(ctx.Name+" hauls the lever down. With a clank the grinding wheel catches the drive and begins to spin.").
				Show("lever", "down").Show("wheel", "turning")
		}
		return kit.Say("You heave the lever up. The grinding wheel slips out of gear, slows, and stops.").
			Echo(ctx.Name+" heaves the lever up. The grinding wheel slips out of gear, slows, and stops.").
			Show("lever", "up").Show("wheel", "still")
	case ctx.Verb == "turn" && ctx.Mentions("gear", "gears", "cog", "wheel"):
		return kit.Say("The wheel is far too heavy to turn by hand. The lever beside it puts it in gear.")
	case (ctx.Verb == "assemble" || ctx.Verb == "make" || ctx.Verb == "grind") && ctx.Mentions("lens"):
		switch {
		case ctx.Has(ctx.Room, "lens"): // the world set ctx.Room, and Check proved it is us
			return kit.Say("You already carry a brass lens from this bench. One is all the Astronomer asks.")
		case !turning && !ctx.Has(library, "feather"):
			return kit.Say("You set the lens blank to the grinding wheel, but the wheel is still. The lever beside it puts it in gear.")
		case !ctx.Has(library, "feather") && ctx.Has("", "feather"):
			return kit.Say("The glass comes off the wheel true but cloudy. Your feather leaves scratches on it: it is not one of the library's. " +
				"Only a silver feather from the library is fine enough for star-glass.")
		case !ctx.Has(library, "feather"):
			return kit.Say("The glass comes off the wheel true but cloudy. It wants polishing with something finer than any cloth: " +
				"the plans say a silver feather, from the library.")
		}
		// The feather is a tool, not an ingredient: it is not taken, so the
		// player keeps a token of every room the quest passes through.
		r := kit.Say(
			"You hold the blank to the humming wheel until its curve is true, then polish it with the silver feather until it holds the lantern light like water.",
			"You press it into a brass ring from the bench. The feather is none the worse.")
		if !turning {
			// Someone stopped the wheel: the player puts it back in gear,
			// in the same command, for everyone.
			r = kit.Say("The wheel is still, so you haul the lever down first. With a clank it catches the great gears' drive.").
				Then(r.Lines...).Show("lever", "down").Show("wheel", "turning").
				Echo(ctx.Name + " hauls the lever down, and the grinding wheel catches the drive.")
		}
		// The others here hear it too: at most kit.MaxEchoes (2) lines, so
		// the lever's line above and this one fit together.
		r = r.Echo(ctx.Name + " grinds a lens at the humming wheel, polishes it with a silver feather and rings it in brass.")
		// Short item text: every lens carries it, stored at the deposit of
		// the player who earns it.
		return r.Give("lens", "brass lens", "Ground at the tinker's, ringed in brass.").
			Then("You receive the brass lens.").Solve()
	case ctx.Verb == "examine" && ctx.Mentions("gear", "gears", "cog", "wheel"):
		if turning {
			return kit.Say("The great gears turn overhead with a patient clatter, and the grinding wheel by the anvil spins with them.")
		}
		return kit.Say("The great gears turn overhead, driven by the furnace's steam, but the grinding wheel by the anvil is still. The lever beside it puts it in gear.")
	}
	if s := about(ctx.Verb, ctx.Args); s != "" {
		return kit.Say(s)
	}
	return kit.Unknown(ctx) // the world answers in its own voice
}

// about describes the rest of the workshop to examine and read. It takes
// plain words, not a kit.Ctx: on chain, every top-level function whose
// signature names another package's type costs ~100k gas to load.
func about(verb string, args []string) string {
	if verb != "examine" && verb != "read" {
		return ""
	}
	for _, a := range args {
		switch a {
		case "plans", "plan", "note", "blueprint", "map":
			return plans
		case "lever":
			return "An iron lever beside the grinding wheel. Down, the wheel takes the great gears' drive; up, it rests."
		case "anvil", "blank":
			return "A lens blank of clear glass waits on the anvil, rimmed for brass but not yet ground."
		case "glass", "table":
			return "The glass bench, where ground lenses cool on a cloth. It is empty: every lens made here leaves with its maker."
		case "bench", "workbench", "stool", "chair":
			return "The tinker's workbench, scarred by every tool in the Warren, its stool pushed back as if someone had just stood up."
		case "clock":
			return "A tall clock, wound with the brass key that leans against the stock. It ticks louder while the wheel turns."
		case "key":
			return "A brass key as long as your arm, for winding the clock, and far too heavy to carry off."
		case "furnace", "cauldron":
			return "The glass furnace bubbles away. Every lens made here begins as a ladleful of it."
		case "chest", "toolbox":
			return "The tinker's toolbox. It is locked, and chalked on the lid: TOOLS STAY."
		case "crate", "crates", "barrel", "barrels", "stock":
			return "Brass rings, glass blanks, and a great many things that might one day be useful."
		case "pipe", "pipes":
			return "The pipes knock and sigh, as if the workshop were thinking."
		case "window":
			return "A grimy window. Through it, the Warren goes about its business."
		case "sawdust", "filings", "floor":
			return "Sawdust and brass filings, swept into drifts and never quite away."
		}
	}
	return ""
}
