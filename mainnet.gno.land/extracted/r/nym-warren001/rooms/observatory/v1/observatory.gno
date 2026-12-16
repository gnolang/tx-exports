// Package observatory is the Observatory, one of the rooms Warren launches
// with and the end of the Star Chart quest (the library, rooms/library/v1,
// describes the whole of it).
//
// The telescope is a templates.Lock whose code is different for every
// player: templates.Code(this room's path, the player's address, 4), which
// the library's star atlas reveals to each reader as the bearing of their
// own star. So a bearing cannot be passed around, only found. The right one
// grants a star chart signed with the player's name, and solves the room,
// which puts the player among its first solvers. The first chart ever drawn
// here also wakes the star-stone, for everyone, for good. Both are told to
// the others on the roof (kit.Reply.Echo): a star found is worth hearing.
package observatory

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/templates/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// tinker grinds the only lenses that fit the telescope's eyepiece. The
// world stamps every item with the room that minted it, and no room can
// forge that stamp.
const tinker = "gno.land/r/nym-warren001/rooms/tinker/v1"

// testOwner owns the room under gno test only (see owner): the key the
// launch rooms are deployed with. If you copy this room, put your own
// address here.
const testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

// telescope answers "dial 4815 on telescope" (and "dial 4815"); its flag
// "lock-telescope" remembers who has found their star. A function, not a
// package variable, as in the library: a variable's value would be stored
// in the realm at the deployer's deposit and read back in every
// transaction that uses it; code is neither.
func telescope() templates.Lock {
	return templates.Lock{
		Name:   "telescope",
		Noun:   "dial",
		Digits: 4,
		Reward: kit.Grant{Kind: "chart", Name: "star chart"}, // handle signs the note
		Solves: true,
		Right:  "The telescope swings, slow as a sleeper turning over, and stops. In the eyepiece one star burns steady and close, as if it had been waiting. You chart it by lantern light.",
		Wrong:  "The telescope swings and settles on empty sky. That is not your star: every reader's bearing is different, and the atlas in the library has yours.",
	}
}

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Observatory",
		Blurb: "The ladder brings you up through a hatch onto a roof grown soft with moss, open to the night: " +
			"there is nothing overhead but stars. A brass telescope stands on a rug at the centre, its dial waiting for a bearing. " +
			"A globe and a ticking orrery keep it company, the Astronomer's logbook lies open by a candle, " +
			"and an owl keeps watch from the parapet.",
		// The star-stone (crystal) starts dim; the first chart wakes it. Only
		// what the blurb names, and no more: the world parses the whole spec
		// again to check every scene change (on chain some 80k gas a clause).
		// The owl perches on the parapet, against the stars of the back wall.
		Scene: "bg=stars;floor=moss;light=lantern@2,2;light=l2:lantern@9,2;prop=crystal@4,1;prop=telescope@6,3;" +
			"prop=rug@5,4;prop=r2:rug@6,4;prop=globe@8,2;prop=orrery:gear.turning@3,3;prop=charts:map@9,4;" +
			"prop=table@2,5;light=candle@3,5;prop=logbook:book.open@4,5;prop=chair@1,5;prop=owl@11,0",
		Verbs: "dial,turn,read",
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
	switch {
	case telescope().IsOpen(ctx):
		return "The telescope still points at your star."
	case ctx.Has(tinker, "lens"):
		return "The telescope waits for your lens and your star's bearing. (dial <bearing> on telescope)"
	}
	return "The telescope has no eyepiece. Its brass dial waits for a bearing."
}

// handle answers every command the world does not. It starts with the kit
// guard and is unexported: only the world, through the func it was handed
// at registration, can call it.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	switch {
	case ctx.Verb == "read" && len(ctx.Args) == 0:
		ctx.Args = []string{"logbook"} // the one thing here to read
	case ctx.Verb == "use" && ctx.Mentions("lens", "telescope", "eyepiece"):
		ctx.Verb, ctx.Args = "examine", []string{"telescope"} // the world passes on verbs it does not know
	}
	dial := ctx
	if ctx.Verb == "turn" { // "turn dial to 4815" is dialling
		dial.Verb = "dial"
	}
	scope := telescope()
	charted := scope.IsOpen(ctx)
	if r, ok := scope.Handle(dial); ok {
		switch {
		case charted:
			return kit.Say("Your star is charted already, and the chart is yours. The telescope swings back to it all the same.")
		case !ctx.Has(tinker, "lens"):
			return kit.Say("You turn the dial, but the telescope has no eyepiece: without a lens of your own there is nothing to see.")
		case len(r.Grants) == 1: // the right bearing: sign the chart
			// Short: every chart carries its note, stored at the deposit of
			// the player who earns it.
			r.Grants[0].Note = "Bearing " + templates.Code(ctx.Room, ctx.Actor, 4) + ", charted by " + ctx.Name +
				" at block " + strconv.FormatInt(ctx.Height, 10) + "."
			r = r.Then("The Astronomer's logbook takes your name, among those who have found their star.").
				Echo(ctx.Name + " dials a bearing. The telescope swings, slow as a sleeper, and settles on a star of their own.")
			// The first chart ever drawn here wakes the star-stone for
			// everyone. A scene change costs its player some 3M gas on chain
			// (the world re-parses this spec to check it), so only that first
			// one pays.
			if ctx.State("crystal") != "glow" {
				const woke = "On its stand, the star-stone wakes and begins to glow."
				r = r.Then(woke).Echo(woke).Show("crystal", "glow")
			}
			r = r.Then("The Star Chart is yours, and the quest is done. Next, build a room of your own: " +
				"the Warden in the commons (home takes you there) and the signpost in the portal hall show how.")
		}
		return r
	}
	if ctx.Verb == "examine" && ctx.Mentions("telescope", "eyepiece") { // "look through telescope"
		switch {
		case charted:
			return kit.Say("Your star burns steady in the eyepiece, exactly where your chart says it is.")
		case ctx.Has(tinker, "lens"):
			return kit.Say("You fit your brass lens to the eyepiece. The sky swims with more stars than you could name. " +
				"The dial under the barrel wants a four-digit bearing: dial <bearing> on telescope.")
		}
		return kit.Say("The telescope has no eyepiece. Its owner expects each stargazer to bring a lens of their own.")
	}
	if ctx.Verb == "examine" && ctx.Mentions("crystal", "stone", "star-stone") {
		if ctx.State("crystal") == "glow" {
			return kit.Say("The star-stone glows softly. It woke when the first star was charted from this floor.")
		}
		return kit.Say("A star-stone, dark as a cold coal. The logbook says it wakes when someone first charts a star here.")
	}
	if s := about(ctx.Verb, ctx.Args); s != "" {
		return kit.Say(s)
	}
	return kit.Unknown(ctx) // the world answers in its own voice
}

// about describes the rest of the observatory to examine and read. It takes
// plain words, not a kit.Ctx: on chain, every top-level function whose
// signature names another package's type costs ~100k gas to load.
func about(verb string, args []string) string {
	if verb != "examine" && verb != "read" {
		return ""
	}
	for _, a := range args {
		switch a {
		case "logbook", "book", "log":
			return `The Astronomer's logbook lies open: "Each reader of the atlas below finds a star of their own. ` +
				`Dial its bearing here (dial 1234 on telescope) and the telescope will find it. Chart it; keep the chart." ` +
				`Below run the names of everyone who has charted a star from this floor.`
		case "dial":
			return "A brass dial under the telescope's barrel, four wheels of digits. It takes a bearing: dial <bearing> on telescope."
		case "charts", "map", "maps":
			return "Star charts are pinned up by the dozen, each with one star ringed and a name signed beneath."
		case "globe":
			return "A globe of the heavens, not the earth: the stars are pricked through it in brass."
		case "orrery", "gear":
			return "A brass orrery ticks through the year. Its little planets never quite agree with the sky."
		case "sky", "stars", "star":
			return "There is nothing overhead but sky, and more stars than the atlas downstairs could hold."
		case "moss", "roof", "floor":
			return "Moss has grown over the roof's old flagstones, soft and silent underfoot."
		case "table", "chair", "candle":
			return "The Astronomer's table: a chair, a candle in a dish, and the logbook open at the latest page."
		case "hatch", "ladder", "trapdoor":
			return "The ladder goes back down to the library."
		case "owl", "parapet":
			return "An owl keeps watch from the parapet, its gold eyes on the sky. It blinks at you slowly, as if you were a comet that had come too close."
		}
	}
	return ""
}
