// Package archive is the Archivist's Door, under the library, which opens for a star charter who answers three questions about what they have seen in the Warren.
package archive

import (
	"crypto/sha256"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// observatory makes the star charts the Archivist asks to see. The
	// world stamps every item with the room that minted it, so a chart
	// made anywhere else is not one.
	observatory = "gno.land/r/nym-warren001/rooms/observatory/v1"
	// testOwner owns the room under gno test only (see owner): the key the
	// launch rooms are deployed with. If you copy this room, put your own
	// address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// questions is how many questions the Archivist has. Each player is
	// asked three of them.
	questions = 12
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Archivist's Door",
		Blurb: "Under the library, a vaulted room of card drawers that climb into the dark. " +
			"An iron door stands shut to the north, and set in it is a brass face with half-closed eyes: the Archivist, " +
			"who remembers everything there is to see in the Warren and opens only for those who have looked as closely. " +
			"Talk to the archivist. The ladder goes back up to the library.",
		Scene: "bg=stone;floor=stone;prop=bookshelf@0,0;prop=s2:bookshelf@2,0;prop=s3:bookshelf@9,0;prop=s4:bookshelf@11,0;" +
			"prop=s5:bookshelf@0,2;prop=s6:bookshelf@11,2;light=candle@4,1;light=c2:candle@7,1;prop=door@5,1;" +
			"prop=table@3,4;prop=chair@2,4;prop=crate@8,5;light=lantern@9,4",
		Verbs: "go,talk,ask,answer,read",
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

// question returns the Archivist's question i (0 to questions-1) and the
// answers it takes. Every question names the room to look in and the thing
// to look at, and the room's own words hold the answer, so a player who
// examines what they pass can answer it. The launch rooms' text is fixed
// in code that cannot change, and archive_test walks those rooms to check
// that every answer is still there.
func question(i int) (string, []string) {
	switch i {
	case 0:
		return "Count the stone rabbits in the commons and the library. How many are there?", []string{"two", "2"}
	case 1:
		return "What is chalked on the lid of the tinker's toolbox?", []string{"tools stay"}
	case 2:
		return "How many volumes long is the history of weather on the library's shelves?", []string{"ninety", "90", "ninety volumes", "90 volumes", "ninety-volume"}
	case 3:
		return "What sleeps by the candles in the library?", []string{"cat", "ginger cat"}
	case 4:
		return "What keeps watch from the observatory's parapet?", []string{"owl"}
	case 5:
		return "What is the soup in the commons mostly made of?", []string{"leeks", "leek"}
	case 6:
		return "What has someone inked on the library's globe?", []string{"rabbit", "tiny rabbit"}
	case 7:
		return "What winds the tall clock in the tinker's workshop?", []string{"key", "brass key"}
	case 8:
		return "What colour is the ledger under the Warden's arm, in the commons?", []string{"red"}
	case 9:
		return "What has grown over the observatory's roof?", []string{"moss"}
	case 10:
		return "What does the water of the commons' fountain taste of?", []string{"stone"}
	}
	return "What is the stone rabbit in the library reading?", []string{"book", "stone book"}
}

// asked returns the three questions room asks actor, in order: different
// players get different questions, so one player's answers do not open the
// door for another. It reads like templates.Code: a hash of the room's path
// and the player's address.
func asked(room string, actor address) [3]int {
	sum := sha256.Sum256([]byte(room + "|" + actor.String()))
	var out [3]int
	n := 0
	for _, b := range sum {
		q := int(b) % questions
		if n > 0 && out[0] == q || n > 1 && out[1] == q {
			continue
		}
		out[n] = q
		n++
		if n == 3 {
			break
		}
	}
	return out
}

// handle answers every command the world does not. Only the world can call
// it, and kit.Check refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	done := 0 // questions this player has answered, kept in the world as their flag
	if f := ctx.Flag("answered"); f != "" {
		done = int(f[0] - '0')
	}
	charted := ctx.Has(observatory, "chart")
	qs := asked(ctx.Room, ctx.Actor)
	if done < 3 && charted && ctx.Verb != "answer" && ctx.Verb != "go" {
		// A word typed on its own ("owl", "tools stay") is an answer when
		// it is the right one. The world passes on verbs it does not know.
		_, answers := question(qs[done])
		if right(answers, ctx.Verb, ctx.Args, false) {
			ctx.Args = append([]string{ctx.Verb}, ctx.Args...)
			ctx.Verb = "answer"
		}
	}
	switch ctx.Verb {
	case "go":
		exit := ctx.Arg(0)
		if ctx.Mentions("door") {
			exit = "north"
		}
		if exit == "north" && done < 3 {
			return kit.Say("The iron door does not move. The Archivist opens it for those who have answered its three questions.")
		}
		if ctx.HasExit(exit) {
			return kit.Say().Go(exit)
		}
		return kit.Say("You can't go that way.")
	case "talk", "ask", "answer":
		// Answered is answered, chart or no chart: the door stays open.
		if done == 3 {
			return kit.Say("\"You have answered, reader,\" says the Archivist. \"The door is open to you.\"")
		}
		if !charted {
			if ctx.Has("", "chart") {
				return kit.Say("The brass face opens one eye and squints at your chart. \"That was not drawn in the observatory. " +
					"I keep the records of those who have charted a star there, above the library.\"")
			}
			return kit.Say("The brass face opens one eye. \"I keep the records of those who have charted a star. " +
				"Come back with your chart from the observatory, above the library.\"")
		}
		q, answers := question(qs[done])
		if ctx.Verb != "answer" {
			return kit.Say("The brass face opens both eyes. \"You have charted a star, so you know how to look. Now tell me what you saw.\"",
				ask(done, q))
		}
		if len(ctx.Args) == 0 {
			return kit.Say("Answer what? " + ask(done, q))
		}
		if !right(answers, ctx.Args[0], ctx.Args[1:], true) {
			return kit.Say("\"No,\" says the Archivist. \"Look again, and look closely.\" " + ask(done, q))
		}
		if done < 2 {
			next, _ := question(qs[done+1])
			return kit.Say("\"Just so,\" says the Archivist.", ask(done+1, next)).
				Set("answered", string(rune('1'+done)))
		}
		return kit.Say("\"Three for three,\" says the Archivist, and the iron door grinds open to the north.",
			"\"The Astronomer and the Tinker went through it, to read what the starlight writes. Neither came back to tidy up.\"",
			"A reader's card slides out of a drawer. It is yours.").
			Echo(ctx.Name+" answers the Archivist's third question. The iron door grinds open, and a card slides from a drawer.").
			Give("card", "reader's card", "Admits "+ctx.Name+" to the archive's stacks. Signed with a brass thumbprint.").
			Set("answered", "3").
			Solve()
	case "read", "examine":
		if ctx.Mentions("drawer", "drawers", "card", "cards") {
			return kit.Say("Card drawers climb the walls, each card a thing someone noticed somewhere in the Warren. The Archivist knows every one by heart.")
		}
		if ctx.Mentions("archivist", "face", "door", "brass") {
			return kit.Say("A brass face set in the iron door, its eyes half closed. It asks three questions of each visitor, never the same three. Talk to the archivist.")
		}
	}
	return kit.Unknown(ctx)
}

// ask is the Archivist asking question n (0, 1 or 2) of three.
func ask(n int, q string) string {
	return "\"Question " + string(rune('1'+n)) + " of three: " + q + "\" (answer <words>)"
}

// right reports whether the words first, then rest, joined by spaces, are
// one of answers. With lead, as after "answer", up to two words may come
// before it ("faintly of stone", "mostly leeks"); a word typed on its own
// must be the answer exactly, or "examine stone" would answer too.
func right(answers []string, first string, rest []string, lead bool) bool {
	words := append([]string{first}, rest...)
	for skip := 0; skip < len(words) && (skip == 0 || lead && skip <= 2); skip++ {
		s := words[skip]
		for _, w := range words[skip+1:] {
			s += " " + w
		}
		for _, a := range answers {
			if s == a {
				return true
			}
		}
	}
	return false
}
