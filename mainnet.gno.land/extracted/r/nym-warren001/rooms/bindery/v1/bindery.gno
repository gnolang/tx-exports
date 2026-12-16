// Package bindery is the Bindery, the end of the Lost Index, where a page of starlight is bound into an index that names the realm behind everything its reader carries.
package bindery

import (
	"strconv"
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// lightwell writes the only pages the index takes. The world stamps
	// every item with the path of the room that minted it, so a page made
	// anywhere else is refused.
	lightwell = "gno.land/r/nym-warren001/rooms/lightwell/v1"
	// testOwner owns the room under gno test only (see owner): the key the
	// launch rooms are deployed with. If you copy this room, put your own
	// address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// card is pinned to the press.
	card = "Pinned to the press, in the Astronomer's hand: BIND YOUR PAGE INTO THE INDEX, AND THE INDEX WILL NAME YOUR MAKERS. (bind page)"
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Bindery",
		Blurb: "A workshop under the eaves: a press, a pot of glue gone hard, thread on a spindle, and a great book " +
			"open on the bench with its last pages missing. A card is pinned to the press. " +
			"The stair goes back down to the lightwell.",
		Scene: "bg=wood;floor=wood;prop=window.night@4,0;prop=w2:window.night@7,0;light=lantern@2,2;" +
			"prop=press:anvil@4,3;prop=index:book.open@6,3;prop=bench:table@7,3;prop=glue:cauldron@9,2;" +
			"prop=crate@0,6;prop=barrel@1,6;prop=chair@8,4",
		Verbs: "bind,read",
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

// handle answers every command the world does not. Only the world can call
// it, and kit.Check refuses any other caller.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	// makers lists the distinct realms that minted what the player
	// carries, in the order they got it, this room left out. A realm is a
	// package path: what the world stamped on each item when it was made.
	// (A closure: a top-level function whose signature names kit.ItemRef
	// would cost every command some 100k gas more to load.)
	makers := func() []string {
		var out []string
	next:
		for _, it := range ctx.Held {
			if it.Issuer == ctx.Room {
				continue
			}
			for _, o := range out {
				if o == it.Issuer {
					continue next
				}
			}
			out = append(out, it.Issuer)
		}
		return out
	}
	switch ctx.Verb {
	case "bind", "press", "use", "sew", "glue":
		if ctx.Verb != "bind" && !ctx.Mentions("page", "press", "book", "index") {
			break
		}
		if !ctx.Has(lightwell, "page") {
			if ctx.Has("", "page") {
				return kit.Say("The index will not take your page: it was not written in the lightwell.")
			}
			return kit.Say("You have no page to bind. The pages the index takes are written by the starlight in the lightwell, below.")
		}
		if ctx.HasFlag("bound") {
			return kit.Say("Your page is bound into the index already. read index shows what it names now.")
		}
		realms := makers()
		lines := []string{"You lay your page of starlight in the great book and bring the press down. " +
			"When you lift it, the page has taken ink from everything you carry, and names the realm that made each thing:"}
		lines = append(lines, listed(realms)...)
		lines = append(lines, "The index of makers is yours: "+strconv.Itoa(len(realms))+" realms, every one a package anyone can read.")
		return kit.Say(lines...).
			Echo(ctx.Name+" binds a page into the great index, and the book names every realm behind what they carry.").
			Give("index", "index of makers", note(ctx.Name, realms)).
			Set("bound", "1").
			Solve()
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("card", "press") {
			return kit.Say(card)
		}
		if ctx.Mentions("index", "book") {
			if !ctx.HasFlag("bound") {
				return kit.Say("The great book's last pages are missing. Bind a page of starlight into it to begin them.")
			}
			return kit.Say("Your page in the index names the realms behind what you carry now:").Then(listed(makers())...)
		}
		if ctx.Mentions("glue", "pot", "thread", "spindle") {
			return kit.Say("The glue has set hard in its pot, and the thread is wound tight. Whoever worked here left in the middle of a job.")
		}
	}
	return kit.Unknown(ctx)
}

// listed writes realms out in full, as at most maxListed lines of at most
// 240 bytes, so that a reply stays within kit.MaxLines; past that it counts
// the rest.
func listed(realms []string) []string {
	var lines []string
	line := ""
	for i, r := range realms {
		if line != "" && len(line)+2+len(r) > 240 {
			if len(lines) == maxListed-1 {
				return append(lines, line+", and "+strconv.Itoa(len(realms)-i)+" more.")
			}
			lines = append(lines, line+",")
			line = ""
		}
		if line != "" {
			line += ", "
		}
		line += r
	}
	if line != "" {
		lines = append(lines, line+".")
	}
	return lines
}

// maxListed is how many lines listed may take: a bind's reply is one line
// before them and one after, within kit.MaxLines (8).
const maxListed = 5

// note is the index's own text: each realm by its short name, as many as
// fit in kit.MaxItemNote bytes, then how many more there are.
func note(name string, realms []string) string {
	s := name + "'s index names"
	for i, r := range realms {
		sep := ": "
		if i > 0 {
			sep = ", "
		}
		next := s + sep + short(r)
		if i == len(realms)-1 {
			if len(next)+1 <= kit.MaxItemNote {
				return next + "."
			}
		} else if len(next)+len(" and "+strconv.Itoa(len(realms)-i-1)+" more.") <= kit.MaxItemNote {
			s = next
			continue
		}
		return s + " and " + strconv.Itoa(len(realms)-i) + " more."
	}
	return s + " nothing."
}

// short names a realm the way a reader would: a room of this namespace by
// its name ("library"), any other realm by its path after gno.land/r/, and
// without its version.
func short(path string) string {
	s := strings.TrimPrefix(path, "gno.land/r/")
	s = strings.TrimPrefix(s, "nym-warren001/rooms/")
	if i := strings.LastIndex(s, "/v"); i > 0 {
		if _, err := strconv.Atoi(s[i+2:]); err == nil {
			s = s[:i]
		}
	}
	return s
}
