// Package library is the Lamplit Library, one of the rooms Warren launches
// with and the first stop of its quest, the Star Chart, which three rooms
// make, each in its own voice: here a riddle earns a silver feather and a
// star atlas shows every reader the bearing of a star of their own; the
// tinker's workshop (rooms/tinker/v1) grinds a brass lens and polishes it
// only with this library's feathers; the observatory up the ladder
// (rooms/observatory/v1) lets a reader who brings a lens dial their bearing
// and chart their star.
//
// The room is made of templates and keeps nothing of its own: what each
// player has done lives in their flags, which the world stores, so playing
// here costs visitors no storage deposit in this realm. When a reader
// answers the riddle, the others in the room hear the candles gutter (an
// echo, kit.Reply.Echo, which the world keeps in the room's log at the
// reader's deposit). Copy it freely.
package library

import (
	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/templates/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// The other rooms of the quest. The world stamps every item with the
	// path of the room that minted it, and no room can forge that stamp, so
	// a path is all it takes to trust another builder's work: a "brass
	// lens" from any other room does not get past the ladder.
	tinker      = "gno.land/r/nym-warren001/rooms/tinker/v1"
	observatory = "gno.land/r/nym-warren001/rooms/observatory/v1"
	// testOwner owns the room under gno test only (see owner): the key the
	// launch rooms are deployed with. If you copy this room, put your own
	// address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// note, pinned to the ladder, tells players what the way up asks.
	note = `"The great telescope has no eyepiece. Bring a lens of your own, or do not climb. ` +
		`Lenses are ground at the tinker's, across the Threshold. — the Astronomer"`
)

// lectern is the riddle. Answering grants each player one feather (the
// flag "riddle-riddle" remembers who has) and solves the library. "read
// riddle" and "read lectern" both show the question. Item text is short
// because every feather carries it, stored at the deposit of the player who
// earns it.
//
// The templates are built by functions, not held in package variables: a
// variable's value is stored in the realm, at the deployer's deposit, and
// read back object by object in every transaction that uses it. Measured on
// gnodev, the functions store 2.5 KB less and make a look here 0.13M gas
// cheaper (12.33M instead of 12.46M); "read riddle" costs 23k more.
func lectern() templates.Riddle {
	return templates.Riddle{
		Prop: "lectern",
		Noun: "riddle",
		Question: `The book on the lectern reads: "Light every candle and you lose me; blow them out and I come back. ` +
			`I was burning before the first book was written, and the light of me you see tonight left home before you were born. What am I?" ` +
			`(answer <word>)`,
		Answers: []string{"star", "stars", "starlight", "star light", "distant star", "north star"},
		Reward:  kit.Grant{Kind: "feather", Name: "silver feather", Note: "From the lectern's riddle book, light as breath."},
		Right:   "The candles gutter, though there is no draught. When they steady, a silver feather lies across the page.",
		Wrong:   "The candles burn on, unimpressed. Think of what the dark gives back.",
		Solves:  true,
	}
}

// ladder lets up only those who carry the tinker's lens: a pass, not a
// key, so nothing is used up.
func ladder() templates.ItemGate {
	return templates.ItemGate{Exit: "up", Issuer: tinker, Kind: "lens", Refuse: "A note on the bottom rung stops you: " + note}
}

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Lamplit Library",
		Blurb: "Shelves climb the brick walls to the rafters, and two night windows show a sky thick with stars. " +
			"Candles burn either side of a lectern, where a book lies open at a riddle, and a ginger cat sleeps in their warmth. " +
			"By the globe, a star atlas waits on its stand. In the corner, a ladder climbs to a hatch and the observatory above.",
		// The cat sleeps by the candles, on the reader's right; the reader's
		// rug is before the lectern. The room's scene never changes, so the
		// spec can use all 24 clauses: only a scene change re-parses it.
		Scene: "bg=brick;floor=carpet;prop=bookshelf@0,0;prop=s2:bookshelf@2,0;prop=window.night@4,0;prop=w2:window.night@7,0;" +
			"prop=s3:bookshelf@9,0;prop=s4:bookshelf@11,0;prop=s5:bookshelf@0,2;prop=s6:bookshelf@0,3;prop=s7:bookshelf@11,2;" +
			"prop=s8:bookshelf@11,3;prop=lectern:book.open@5,2;light=candle@4,2;light=c2:candle@6,2;prop=rug@5,3;prop=cat@6,3;" +
			"prop=atlas:book@8,4;prop=globe@9,4;light=lantern@1,5;prop=table@2,5;prop=chair@3,5;prop=statue@9,2;prop=plant@11,6",
		Verbs: "go,read,answer,climb", // go, so that the ladder's gate sees every move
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

// describe adds what this player should notice to every look. It runs on
// each look and arrival, so it only reads flags and items, which is cheap.
func describe(cur realm, ctx kit.Ctx) string {
	kit.Check(ctx, cur)
	lectern, ladder := lectern(), ladder()
	s := "A riddle lies open on the lectern, waiting for an answer: read riddle, then answer <word>."
	if lectern.Solved(ctx) {
		s = "The riddle on the lectern is answered; its feather is yours."
	}
	if ladder.Allows(ctx) {
		return s + "\nYou carry a lens from the tinker's: the ladder is yours to climb."
	}
	return s + "\nA note is pinned to the bottom rung of the ladder."
}

// handle answers every command the world does not. It starts with the kit
// guard and is unexported: only the world, through the func it was handed
// at registration, can call it.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	lectern, ladder := lectern(), ladder()
	// A guess typed on its own ("star", "moon") is an answer, and "use
	// ladder" is climbing. The world passes any verb it does not know to the
	// room, declared or not.
	if len(ctx.Args) == 0 && (isAnswer(lectern.Answers, ctx.Verb) || nearMiss(ctx.Verb) != "" && !lectern.Solved(ctx)) {
		ctx.Verb, ctx.Args = "answer", []string{ctx.Verb}
	}
	if ctx.Verb == "use" && ctx.Mentions("ladder", "lens", "hatch") {
		ctx.Verb = "climb"
	}
	switch ctx.Verb {
	case "climb": // "climb ladder" is going up, through the same gate
		ctx.Verb, ctx.Args = "go", []string{"up"}
	case "answer": // a near miss gets a nudge rather than the plain "wrong"
		if len(ctx.Args) == 1 && !lectern.Solved(ctx) {
			if hint := nearMiss(ctx.Args[0]); hint != "" {
				return kit.Say(hint)
			}
		}
	case "read", "examine", "open":
		if ctx.Mentions("atlas") {
			// The observatory lock's code for this reader, computed as the
			// lock computes it: never stored, and no use to anyone else.
			return kit.Say(
				"The star atlas falls open at a page you have never seen, as if it had been waiting for you.",
				"One star on it is ringed in silver ink. Beside it, in a small neat hand: bearing "+templates.Code(observatory, ctx.Actor, 4)+".",
				"Every reader finds a different star in this atlas. This one is yours: dial its bearing on the telescope upstairs.")
		}
	}
	if ctx.Verb == "go" && ctx.Arg(0) == "up" && ctx.Has("", "lens") && !ladder.Allows(ctx) {
		return kit.Say("Your lens was not ground in the tinker's workshop, and the note on the ladder is plain: " +
			"the Astronomer lets up only those who bring one of the tinker's lenses.")
	}
	if r, ok := lectern.Handle(ctx); ok {
		if len(r.Grants) > 0 {
			// The right answer, the first time: everyone else in the room
			// sees the candles gutter and the feather taken (the reader
			// reads the Riddle's Right). Within kit.MaxEchoLen for any two
			// names of 16 letters, the longest a player can take.
			r = r.Echo(ctx.Name + " answers the riddle. The candles gutter, a silver feather settles on the page, and " +
				ctx.Name + " takes it.")
		}
		return r
	}
	if (ctx.Verb == "pet" || ctx.Verb == "stroke" || ctx.Verb == "pat" || ctx.Verb == "wake") && ctx.Mentions("cat") {
		return kit.Say("The cat purrs without waking, and stretches one paw toward the nearest candle.")
	}
	if r, ok := ladder.Handle(ctx); ok { // gates before Walk
		return r
	}
	if r, ok := templates.Walk(ctx); ok {
		return r
	}
	if s := about(ctx.Verb, ctx.Args); s != "" {
		return kit.Say(s)
	}
	return kit.Unknown(ctx) // the world answers in its own voice
}

// isAnswer, nearMiss and about take plain words, not a kit.Ctx: on chain,
// a top-level function whose signature names another package's type costs
// ~100k gas more to load.
func isAnswer(answers []string, word string) bool {
	for _, a := range answers {
		if word == a {
			return true
		}
	}
	return false
}

func nearMiss(word string) string {
	switch word {
	case "moon":
		return "The moon only borrows its light, and candles never hide it. Close, though."
	case "sun":
		return "The sun is one of them, but no candle ever hid it. Think farther away."
	case "candle", "fire", "flame", "light", "lamp":
		return "A flame you could blow out. This light is beyond the reach of any breath."
	}
	return ""
}

func about(verb string, args []string) string {
	if verb != "examine" && verb != "read" {
		return ""
	}
	for _, a := range args {
		switch a {
		case "note", "ladder", "rung", "hatch":
			return "A note is pinned to the bottom rung of the ladder: " + note
		case "book", "books", "page":
			return "Two books here are meant for readers: the riddle on the lectern, and the star atlas by the globe."
		case "shelves", "shelf", "bookshelf", "bookshelves":
			return "Almanacs, sea charts, a ninety-volume history of weather. Every spine faces out, and none of them is the one you want."
		case "globe":
			return "An old globe, its oceans rubbed pale by fingers. Someone has inked a tiny rabbit where the Warren might be."
		case "statue", "rabbit":
			return "A stone rabbit reads a stone book. It has been on the same page for a hundred years."
		case "cat":
			return "A ginger cat sleeps curled by the candles, as close to their warmth as it dares. " +
				"One ear turns toward the lectern whenever someone answers wrong."
		case "candle", "candles":
			return "Two tall candles either side of the lectern. They gutter, now and then, though there is no draught."
		case "window", "windows", "sky", "stars":
			return "Through the windows the night is thick with stars, more than you could count before morning."
		}
	}
	return ""
}
