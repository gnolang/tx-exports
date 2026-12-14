// Package commons is the Warren's common room, where every newcomer arrives
// (the launch makes it the world's spawn, so Join and home lead here) and
// builders come back to. The Warden answers questions (how to get around,
// hints for the Star Chart, how to build a room, why strangers' code is
// safe), a noticeboard carries the news, and a fountain is there to drink
// from and wish at. The Threshold, the crossroads of the Warren, is south.
//
// It is written to be copied. The Warden is a templates.Dialogue, whose
// lines are in warden.gno; everything else is a switch on the verb. What a
// player does here is kept by the world, in that player's flags (where they
// are in a conversation), so the room writes nothing to its own realm and
// its visitors never pay it a storage deposit. A wish is the one thing the
// others in the room hear (kit.Reply.Echo), and the world keeps that line
// in the room's log, at the wisher's deposit.
//
// It has no describe func, so a look here runs none of its code: in the
// room every newcomer arrives in, one would run on every Join, every home
// and every look (measured in the portal hall on gnodev: +1.4M gas a look,
// +1.0M an arrival). The blurb speaks to newcomers and old hands alike.
package commons

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// scene draws the hall (see gno.land/p/nym-warren001/scene/v1): brick and
// timber; windows, torches, a map of the Warren and a clock on the back
// wall; the Warden beside his noticeboard and a pot of soup on the fire;
// the fountain and its stone rabbit between two lanterns; two tables with
// their chairs, and room to stand. Wall pieces sit at x = 0, 2, 4, 7, 9, 11
// and nothing sits on the twelve cells an exit can claim, so any exit dug
// later still shows.
const scene = "bg=brick;floor=wood;prop=window@0,0;light=torch@2,0;prop=map@4,0;prop=clock@7,0;" +
	"light=t2:torch@9,0;prop=w2:window@11,0;prop=noticeboard@2,1;prop=warden@3,1;prop=pot:cauldron.bubbling@10,1;" +
	"light=lantern@3,3;prop=fountain@5,3;prop=statue@6,3;light=l2:lantern@8,3;prop=table@2,5;prop=chair@1,5;" +
	"prop=c3:chair@3,5;prop=tb2:table@9,5;prop=c2:chair@8,5;prop=c4:chair@10,5"

// observatory mints the star charts the Warden congratulates players on.
const observatory = "gno.land/r/nym-warren001/rooms/observatory/v1"

func init(cur realm) {
	// gno test shares loaded packages between the packages it tests: once
	// another package's test has imported this room, init runs again for its
	// own tests and finds it registered. On chain init runs once.
	if world.RoomOwner(cur.PkgPath()) != "" {
		return
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur), // the deployer
		Title: "The Commons",
		Blurb: "A long hall of warm brick and old timber, where every traveller to the Warren first arrives. " +
			"A fountain splashes at its heart, watched by a stone rabbit, and soup simmers by the wall. " +
			"The Warden keeps the noticeboard and knows the way to everything, the Star Chart quest included: talk to warden. " +
			"South is the Threshold, the crossroads of the Warren.",
		Scene: scene,
		// Declared verbs are listed by help ("This room: talk, choose, ...").
		// examine and take are the world's verbs, but it still asks the room
		// about things that are not items, so they need no declaring; nor
		// does eat, which the world passes on like any verb it does not know.
		Verbs: "talk,choose,read,drink,wish",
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

// handle answers every command the world does not handle itself. It is
// unexported, so only the world (which holds it since RegisterRoom) can call
// it, and it starts with the kit guard, which refuses any caller but a
// Warren world asking about this very room.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	// A bare "2" is "choose 2". The world passes on verbs it does not know.
	if len(ctx.Args) == 0 && len(ctx.Verb) == 1 && ctx.Verb[0] >= '1' && ctx.Verb[0] <= '5' {
		ctx.Verb, ctx.Args = "choose", []string{ctx.Verb}
	}
	if r, ok := converse(ctx); ok {
		return r
	}
	switch ctx.Verb {
	case "talk":
		return kit.Say("Nobody else here is much of a talker. Try: talk to warden.")
	case "choose":
		return kit.Say("You are not talking to anyone. Try: talk to warden.")
	case "read":
		// The board is the one thing here to read, so a bare "read" reads it.
		if len(ctx.Args) == 0 || ctx.Mentions("noticeboard", "board", "notices", "notice", "notes", "note") {
			return kit.Say(notices()...)
		}
	case "drink":
		if len(ctx.Args) == 0 || ctx.Mentions("fountain", "water") {
			return kit.Say("You cup your hands and drink. The water is cold and tastes faintly of stone.")
		}
	case "eat", "taste":
		if len(ctx.Args) == 0 || ctx.Mentions("soup", "pot", "bowl") {
			return kit.Say("You ladle out a bowl of soup. It is hot, it is mostly leeks, and it is exactly what you needed.")
		}
	case "wish":
		// The block height picks the line: different from one command to
		// the next, the same for everyone in one block, and free of state.
		// The others here hear the coin go in, in the room's voice; that
		// line is what a wish stores (in the room's log, by the world).
		return kit.Say(wish(ctx.Height)).
			Echo(ctx.Name + " tosses a coin into the fountain and makes a wish. The stone rabbit pretends not to listen.")
	case "take":
		// The world asks the room about a take that names no item here.
		if ctx.Mentions("coin", "coins") {
			return kit.Say("The coins belong to the fountain. Wishes are not refundable.")
		}
	case "examine":
		// Asked only about things that are not items in reach.
		switch {
		case ctx.Mentions("noticeboard", "board", "notices", "notice", "notes", "note"):
			return kit.Say(notices()...)
		case ctx.Mentions("warden", "ledger", "keeper"):
			return kit.Say("The Warden is an old rabbit with a white beard, a navy cap with a gold badge pulled down " +
				"over his ears, and a brown coat. A red ledger of names is tucked under one arm and a brass lantern " +
				"hangs from the other hand. Talk to warden to ask a question.")
		case ctx.Mentions("fountain", "statue", "rabbit", "basin", "water"):
			return kit.Say("A stone basin, its rim worn smooth by elbows. A stone rabbit leans over the water " +
				"as if to drink. Coins glint on the bottom.")
		case ctx.Mentions("clock"):
			// Time in the Warren is the chain's: the clock shows the block height.
			return kit.Say("A tall clock that keeps block time. Its hands point to block " +
				strconv.FormatInt(ctx.Height, 10) + ".")
		case ctx.Mentions("map"):
			return kit.Say("A map of the Warren, inked by many hands: the Threshold at its heart, the first rooms " +
				"around it, and new rooms pencilled in at the edges as builders dig them. North is at the top.")
		case ctx.Mentions("soup", "pot", "cauldron", "fire"):
			return kit.Say("A pot of soup simmers over a low fire, free to anyone passing. It smells of leeks " +
				"and of something nobody has ever named.")
		case ctx.Mentions("table", "tables", "chair", "chairs", "bench"):
			return kit.Say("Long tables worn smooth by elbows, where travellers trade news between rooms.")
		}
	}
	// Anything else gets the world's own answer ("Read what?", "You can't
	// drink that here.", "You see nothing special.").
	return kit.Unknown(ctx)
}

// converse is the Warden's part: "talk to warden" and, while a player is in
// a conversation, "choose <n>". Every talk starts again from the greeting,
// rather than where the player left off: the Warden is the only one here to
// talk to, so nothing else is lost. A player who carries a star chart from
// the observatory is congratulated first (the greeting is 7 lines; this
// makes 8, kit.MaxLines).
func converse(ctx kit.Ctx) (kit.Reply, bool) {
	if ctx.Verb == "talk" {
		ctx.Flags = nil
	}
	r, ok := warden().Handle(ctx)
	if ok && ctx.Verb == "talk" && ctx.Has(observatory, "chart") {
		r.Lines = append([]string{`The Warden spots the star chart under your arm and grins. ` +
			`"You found your star. Now, how about a room of your own?"`}, r.Lines...)
	}
	return r, ok
}

// notices are the noticeboard's pinned notes: one reply, within kit.MaxLines
// lines of at most kit.MaxLineLen bytes (the test checks). Like warden(), the
// room's fixed text is in functions, not package variables: a variable's
// value is stored in the realm, at the deployer's deposit (as variables,
// these lines, the wishes and the board's words stored 2.8 KB more), and
// code is not.
func notices() []string {
	return []string{
		"Notes crowd the noticeboard, the newest pinned on top:",
		"WELCOME, TRAVELLER. This is the commons, where everyone arrives; home brings you back. South is the Threshold, " +
			"the crossroads of the Warren. The Warden knows the way to everything: talk to warden.",
		"LOST: one star chart. Its pieces were last seen in the library (east of the Threshold), " +
			"the tinker's workshop (west of it) and the observatory above the library. Finder keeps it.",
		"ROOMS WANTED. Every room in the Warren was built by a player, and there is space for many more. " +
			"Ask the Warden how, or read the signpost in the portal hall, south of the Threshold.",
		"THE CODE IS OPEN. Type @source in any room to read the code that runs it. The world, the templates " +
			"and kittest live under gno.land/r/nym-warren001 and gno.land/p/nym-warren001.",
		"Scrawled in a corner, in a careful round hand: the fountain grants wishes. probably.",
	}
}

// wishes is how many lines wish has to choose from.
const wishes = 4

// wish is what a wish at the fountain gets: one of wishes lines, chosen by
// the block height.
func wish(height int64) string {
	switch height % wishes {
	case 0:
		return "You close your eyes and make a wish. The fountain keeps it, as fountains do."
	case 1:
		return "You make a wish. Somewhere in the Warren, a gear seems to turn a little faster."
	case 2:
		return "You make a wish. The stone rabbit's ear twitches. Surely not."
	}
	return "You toss a coin and whisper a wish. It sinks, glinting, to join the others."
}
