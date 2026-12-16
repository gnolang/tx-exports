// Package almanac is a room whose book asks each week for something made in other rooms, and counts the weeks a player brings it.
package almanac

// How it works. The week is ctx.Height / WeekBlocks, so the page turns by
// itself and the room needs no keeper. Each page names one or two items
// and the realm that must have minted each (errands.gno); the world stamps
// every item with that realm's path, so a look-alike made anywhere else is
// refused, and the refusal says whose it is. A player's last week, streak
// and grace are three flags the world keeps for them in this room (kit
// allows 8), and the room keeps nothing of its own: no visitor pays a
// storage deposit to this realm. A streak counts the weeks one account
// brought the errand, with one missed week forgiven per streak. It counts
// an account, not a person.

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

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
		Title: "The Almanac",
		Blurb: "A round room papered with calendars, its shelves full of old almanacs. On a lectern lies this year's, open at this week's page: " +
			"each week it asks for something made somewhere in the Warren, and writes down who brings it. Read the almanac to see the page.",
		Scene: "bg=wood;floor=carpet;prop=bookshelf@0,0;light=candle@2,0;prop=clock@4,0;prop=s2:bookshelf@7,0;light=c2:candle@9,0;" +
			"prop=s3:bookshelf@11,0;light=lantern@3,3;prop=almanac:book.open@5,3;prop=lectern:table@6,3;light=l2:lantern@8,3;" +
			"prop=rug@5,5;prop=r2:rug@6,5;prop=globe@1,6;prop=plant@11,6",
		Verbs: "read,present",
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
	w := ctx.Height / WeekBlocks
	wk := strconv.FormatInt(w, 10)
	wants, where := page(w % pages)
	done := ctx.Flag("wk") == wk
	left := strconv.FormatInt(WeekBlocks-ctx.Height%WeekBlocks, 10)
	switch ctx.Verb {
	case "read", "examine", "consult", "open":
		if len(ctx.Args) > 0 && !ctx.Mentions("almanac", "book", "page", "pages", "lectern", "errand", "calendar", "calendars") {
			break
		}
		r := kit.Say("The Almanac lies open at week "+wk+". The page asks for "+list(wants)+".", where)
		next, _ := page((w + 1) % pages)
		r = r.Then("Next week's page asks for " + list(next) + ". This one turns in " + left + " blocks (" + days(WeekBlocks-ctx.Height%WeekBlocks) + ").")
		streak := ctx.Flag("streak")
		switch {
		case done:
			return r.Then("Your name is on this week's page already. Streak: " + streak + ".")
		case streak != "" && lapsed(ctx, w):
			r = r.Then("Your streak of " + streak + " has lapsed; this page starts a new one.")
		case streak != "" && ctx.Flag("wk") == strconv.FormatInt(w-2, 10):
			// Two weeks ago, and the grace not yet used (lapsed, above).
			r = r.Then("Your streak: " + streak + ". You missed last week's page; bring this one and the Almanac forgives that week, once.")
		case streak != "" && ctx.HasFlag("grace"):
			r = r.Then("Your streak: " + streak + ". The Almanac has forgiven one missed week of it already; miss another and it starts again.")
		case streak != "":
			r = r.Then("Your streak: " + streak + ". Miss a week and the Almanac forgives it, once.")
		}
		if ctx.Has(ctx.Room, "leaf") {
			return r.Then("(" + bring(ctx, wants) + ": the Almanac writes each new week into the leaf you carry)")
		}
		return r.Then("(" + hint(wants) + ")")
	case "present", "offer", "show", "bring", "deliver", "hand":
		if done {
			return kit.Say("Your name is on this week's page already. The page turns in " + left + " blocks.")
		}
		return present(ctx, w, wants, where)
	}
	if ctx.Verb == "examine" || ctx.Verb == "read" {
		switch {
		case ctx.Mentions("clock"):
			return kit.Say("A tall clock whose one hand counts blocks, not hours. The page turns in " + left + " blocks.")
		case ctx.Mentions("shelves", "shelf", "bookshelf", "bookshelves", "almanacs"):
			return kit.Say("Almanacs of other years, every page of them signed by whoever brought its errand.")
		case ctx.Mentions("globe"):
			return kit.Say("A globe of the Warren, the Commons at its pole. Someone has inked the Belfry in above this room.")
		}
	}
	return kit.Unknown(ctx) // the world answers in its own voice
}

// present checks what the player brings against the page for week w and,
// if it is all there, takes what the page takes, writes the streak and
// gives a leaf.
func present(ctx kit.Ctx, w int64, wants []want, where string) kit.Reply {
	wk := strconv.FormatInt(w, 10)
	var takes []kit.ItemRef
	took, kept := "", ""
	for _, x := range wants {
		if x.keep {
			// Looked at, never taken, so it need not be named.
			if !ctx.Has(x.issuer, x.kind) {
				return missing(ctx, wk, wants, where, x)
			}
			kept = and(kept, "your "+x.kind)
			continue
		}
		found, why := false, ""
		for _, it := range ctx.Items {
			switch {
			case it.Kind != x.kind:
			case it.Issuer != x.issuer:
				why = "That " + it.Name + " was made by " + it.Issuer + ". The page wants one from " + x.issuer + "."
			case x.dated && !suffix(it.Name, " week "+wk):
				why = "That is the " + it.Name + ". The page wants one from this week, week " + wk + "."
			default:
				if !found {
					takes = append(takes, it)
					took = and(took, "the "+it.Name)
				}
				found = true
			}
		}
		switch {
		case found:
		case why != "":
			return kit.Say(why)
		default:
			return missing(ctx, wk, wants, where, x)
		}
	}

	// The leaf: one per player, written anew each week. A player who
	// carries one of this room's leaves brings it with the errand, and the
	// Almanac takes it back as it gives the new one, so hands never fill
	// with old leaves, and a command never names a stack of them (each
	// item a command names costs it gas).
	var old kit.ItemRef
	bound := false
	for _, it := range ctx.Items {
		if it.Issuer == ctx.Room && it.Kind == "leaf" {
			old, bound = it, true
			break
		}
	}
	if !bound && ctx.Has(ctx.Room, "leaf") {
		return kit.Say("Bring your leaf too: " + bring(ctx, wants) + ". The Almanac writes each new week into the leaf you carry.")
	}

	// The streak: a week in a row adds one; so does a week after a single
	// missed one, once per streak (grace keeps the week forgiven); anything
	// else starts again.
	streak, _ := strconv.Atoi(ctx.Flag("streak"))
	grace := ctx.Flag("grace")
	line := ""
	last, err := strconv.ParseInt(ctx.Flag("wk"), 10, 64)
	switch {
	case err != nil:
		streak, line = 1, "Your first week on the page."
	case last == w-1:
		streak++
		line = "Streak: " + strconv.Itoa(streak) + " weeks."
	case last == w-2 && grace == "":
		streak++
		grace = strconv.FormatInt(w-1, 10)
		line = "Streak: " + strconv.Itoa(streak) + ". The Almanac forgives the week you missed; miss another and the streak starts again."
	default:
		streak, grace = 1, ""
		line = "A new streak begins: 1."
	}
	s := strconv.Itoa(streak)
	leaf := "leaf of week " + wk + ", streak " + s
	r := kit.Say("The Almanac takes " + took + ", and writes your name on the page for week " + wk + ".")
	if kept != "" {
		r = r.Then("It looks long at " + kept + ", copies it into the margin and gives it back.")
	}
	r = r.Then(line)
	if bound {
		r = r.Take(old).Then("It binds your " + old.Name + " into the new one.")
	}
	for _, it := range takes {
		r = r.Take(it)
	}
	r = r.Then("A leaf comes loose in your hand: "+leaf+".").
		Echo(ctx.Name+" brings the Almanac its errand for week "+wk+". Streak: "+s+".").
		Give("leaf", leaf, "From the Almanac: "+ctx.Name+" brought the errand for week "+wk+".").
		Set("wk", wk).Set("streak", s)
	if grace != ctx.Flag("grace") {
		r = r.Set("grace", grace) // "grace=" clears it
	}
	return r.Solve()
}

// missing answers a present that lacks x: the player has it but did not
// name it, or does not have it yet.
func missing(ctx kit.Ctx, wk string, wants []want, where string, x want) kit.Reply {
	if !x.keep && ctx.Has(x.issuer, x.kind) {
		return kit.Say("Name what you bring: " + bring(ctx, wants) + ".")
	}
	return kit.Say("The page for week "+wk+" asks for "+list(wants)+".", "Still missing: "+x.what+". "+where)
}

// lapsed reports whether the player's streak can no longer go on in week
// w: their last page was more than one week ago, or two weeks ago with the
// one forgiven week used already.
func lapsed(ctx kit.Ctx, w int64) bool {
	last, err := strconv.ParseInt(ctx.Flag("wk"), 10, 64)
	return err != nil || last < w-2 || last == w-2 && ctx.HasFlag("grace")
}

// list names what a page wants, in a sentence.
func list(wants []want) string {
	s := ""
	for _, x := range wants {
		s = and(s, x.what)
	}
	return s
}

// hint is the command that brings a page's errand: present and the kinds
// it takes, or the first kind if it takes nothing.
func hint(wants []want) string {
	s := ""
	for _, x := range wants {
		if !x.keep {
			s = and(s, x.kind)
		}
	}
	if s == "" {
		s = wants[0].kind
	}
	return "present " + s
}

// bring is the command that brings this week's errand for this player:
// hint, and the leaf if they carry one of this room's.
func bring(ctx kit.Ctx, wants []want) string {
	if ctx.Has(ctx.Room, "leaf") {
		return hint(wants) + " and leaf"
	}
	return hint(wants)
}

// and joins two phrases with " and ".
func and(a, b string) string {
	if a == "" {
		return b
	}
	return a + " and " + b
}

// suffix reports whether s ends with end.
func suffix(s, end string) bool {
	return len(s) >= len(end) && s[len(s)-len(end):] == end
}

// days says how long n blocks are at mainnet's 3.51 s a block, rounded.
func days(n int64) string {
	h := (n*351 + 180000) / 360000
	switch {
	case n*351 < 360000:
		return "under an hour"
	case h <= 1:
		return "about an hour"
	case h < 48:
		return "about " + strconv.FormatInt(h, 10) + " hours"
	}
	return "about " + strconv.FormatInt((h+12)/24, 10) + " days"
}
