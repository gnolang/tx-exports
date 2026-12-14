// Package glass is the Glass Room, a door for people who read code: it wants two words that are different for every player, and its only clue is this source.
package glass

import (
	"crypto/sha256"
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// here is this realm's own path. First mixes it into every first word, so
// another room built from this code asks for other words.
const here = "gno.land/r/nym-warren001/rooms/glass/v1"

// testOwner owns the room under gno test only (see owner): the key the
// launch rooms are deployed with. If you copy this room, put your own
// address here.
const testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Glass Room",
		Blurb: "Every wall here is glass, and behind it the room's own works turn in plain sight. " +
			"A door of smoked glass stands shut to the north, and etched across it: FOR THOSE WHO READ CODE. " +
			"It wants two words that nobody here will say. The only clue is this room's code: type @source.",
		// The works are two turning gears; the panes are crystals; the book
		// on its stand is the code. Nothing here changes state, so a
		// command never pays to check a scene change.
		Scene: "bg=stars;floor=tile;light=lantern@2,2;light=l2:lantern@9,2;prop=gear.turning@4,1;" +
			"prop=g2:gear.turning@7,1;prop=crystal.glow@0,2;prop=c2:crystal.glow@11,2;prop=c3:crystal@2,5;" +
			"prop=c4:crystal@9,5;prop=book.open@6,3;prop=rug@5,4",
		Verbs: "go,whisper,read",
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

// First returns the first of the two words the glass door wants from addr.
// It reads nothing but its argument and changes nothing, so anyone may ask
// the chain for it, at no cost:
//
//	gnokey query vm/qeval -remote <rpc> -data 'gno.land/r/nym-warren001/rooms/glass/v1.First("g1...")'
func First(addr address) string {
	sum := sha256.Sum256([]byte(here + "|" + addr.String()))
	switch sum[0] % 16 {
	case 0:
		return "amber"
	case 1:
		return "cobalt"
	case 2:
		return "ivory"
	case 3:
		return "russet"
	case 4:
		return "saffron"
	case 5:
		return "umber"
	case 6:
		return "violet"
	case 7:
		return "copper"
	case 8:
		return "indigo"
	case 9:
		return "jade"
	case 10:
		return "ochre"
	case 11:
		return "pearl"
	case 12:
		return "scarlet"
	case 13:
		return "slate"
	case 14:
		return "teal"
	}
	return "silver"
}

// handle answers every command the world does not. Only the world can call
// it, and kit.Check refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	switch ctx.Verb {
	case "open", "push", "pull":
		if ctx.Mentions("door", "glass") {
			return kit.Say("The door has no handle and no lock. It opens for two whispered words: whisper <first> <second>.")
		}
	case "go":
		exit := ctx.Arg(0)
		if ctx.Mentions("door") {
			exit = "north" // "go through door"
		}
		if exit == "north" && !ctx.HasFlag("glass") {
			return kit.Say("The smoked glass door does not move. It opens only for someone who has whispered their two words to it.")
		}
		if ctx.HasExit(exit) {
			return kit.Say().Go(exit)
		}
		return kit.Say("You can't go that way.")
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("door", "glass", "etching", "words", "plaque") {
			return kit.Say("Etched in the smoked glass: WHISPER <FIRST> <SECOND>. Both words are yours alone.",
				"Below, smaller: The first, the chain will tell anyone who asks it (vm/qeval). "+
					"The second is worked out where no query reaches: read it. @whoami shows the address they are made from.")
		}
		if ctx.Mentions("book", "pages", "stand", "code") {
			return kit.Say("The book's pages are this room's own code, the same that @source prints. It is open at a function called First.")
		}
		if ctx.Mentions("works", "gear", "gears", "wall", "walls", "crystal", "crystals") {
			return kit.Say("Behind the glass, gears turn and catch. Nothing in here is hidden: the room's code is public, and so is everything it does.")
		}
	case "whisper", "speak", "tell":
		if ctx.HasFlag("glass") {
			return kit.Say("The door has cleared for you already. The way north is open.")
		}
		var words []string
		for _, w := range ctx.Args {
			if w != "to" && w != "door" && w != "glass" {
				words = append(words, w)
			}
		}
		if len(words) != 2 {
			return kit.Say("The door wants two words: whisper <first> <second>.")
		}
		if words[0] != First(ctx.Actor) {
			return kit.Say("The glass stays dark. Your first word is not the one it waits for.")
		}
		// The second word is worked out here and in no other function,
		// because vm/qeval can call any function of a package, exported
		// or not. A query cannot reach this: kit.Check above refuses
		// every caller but the world.
		name := ctx.Room[:strings.LastIndex(ctx.Room, "/")]
		name = name[strings.LastIndex(name, "/")+1:]
		a := ctx.Actor.String()
		second := ""
		for i := 1; i <= len(name); i++ {
			second += a[len(a)-i : len(a)-i+1]
		}
		if words[1] != second {
			return kit.Say("The glass warms at your first word, then darkens again at the second.")
		}
		// No Echo: the world already tells the room "<name> solved The
		// Glass Room.", and an echo would store some 110 bytes more in the
		// arc's costliest reply (docs/arc.md).
		return kit.Say("The smoked glass clears, and the door swings open to the north: you read the room, and the room read you.",
			"A shard of clear glass comes away in your hand.").
			Give("shard", "glass shard", "Proof that "+ctx.Name+" read the Glass Room's code.").
			Set("glass", "open").
			Solve()
	}
	return kit.Unknown(ctx)
}
