// Package lanternhall is the Lantern Hall: seven lanterns that seven different players light within one watch, and a gate that then opens for everyone who lit one.
//
// The room keeps nothing in its own realm. Which lanterns burn, the gate
// and two gears are the room's scene state; the watch a player lit a
// lantern in is one flag of theirs. The world stores both.
//
// One lantern each is that flag, and Leave removes the player with all its
// flags: an account that leaves the Warren and joins again is a new player
// here, and may light another. So seven lanterns mean seven player
// records, not seven people, and one account could light all seven alone.
// Telling them apart would need storage in this realm.
//
// A watch is Watch blocks, counted from block 0, so every watch starts and
// ends at a fixed height, whenever its first lantern was lit. Every flame
// goes out when its watch ends, so the hall never sits half lit for good:
// the next watch starts from none. A run lit late in a watch has only what
// is left of it. The gears record the watch the lanterns were lit
// in, as its number modulo 4. A lantern counts only while the gears show
// the current watch, and only as part of the run lit from the first
// lantern, so a flame left from an earlier watch never joins a new run.
// Old flames are shown out a few at a time, by the next commands here (a
// reply may change at most four parts of the scene). What the gears cannot
// do: if nobody acts here for exactly 4, 8, 12... watches, they match
// again and the old flames count, for the rest of that watch.
//
// Each lighting is told to the others in the room, by name; the world
// keeps those lines in the room's log, and the log is how the hall names
// the seven: the room's page shows the whole log (16 lines), while a
// command replays only a few recent ones. The room cannot list all seven
// names in one reply without storing them in its own realm, which would
// charge its visitors.
package lanternhall

import (
	"strconv"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// Watch is the length of a watch, in blocks: 24,615 blocks is one day
	// at mainnet's 3.51 s a block. Seven players have from the first
	// lighting to the watch's end, which is anything from one block to a
	// whole watch. A shorter watch would almost never fill in a quiet
	// world, and a day gives players in every time zone a turn; an
	// unfinished hall is dark again within a day.
	Watch = 24615
	// gate is the exit the gate stands in.
	gate = "north"
	// testOwner owns the room under gno test only (see owner). If you copy
	// this room, put your own address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// Scene: the lanterns are l1 to l7, lit in that order.
	Scene = "bg=cave;floor=stone;light=l1:lantern.out@2,2;light=l2:lantern.out@4,2;light=l3:lantern.out@7,2;" +
		"light=l4:lantern.out@9,2;light=l5:lantern.out@3,4;light=l6:lantern.out@8,4;light=l7:lantern.out@5,5;" +
		"prop=gate:door@7,0;prop=g1:gear@2,0;prop=g2:gear@9,0;prop=plaque:noticeboard@11,2"
	plaque = "Seven lanterns. Each player may light one in a watch (light). When all seven burn, the gate opens for everyone who lit one."
	names  = "The hall tells the others each lighting by name. The hall's page on the web shows its log, " +
		"and in it who lit them, until newer lines push them out."
	again     = "One each means one for each player: an account that leaves the Warren and joins again is a new player here, and may light another."
	watchNote = "A watch is 24,615 blocks, about a day, and starts at a fixed height. When it ends every flame goes out, however late it was lit, " +
		"and the hall starts again. The two gears keep the watch the lanterns were lit in; count tells how long it has left."
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only (see owner)
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Lantern Hall",
		Blurb: "A long dark hall. Seven lanterns hang cold along its walls, and a gate at the far end has no lock and no handle. " +
			"Each player may light one lantern in each day-long watch. When all seven burn, the gate opens for everyone who lit one.",
		Scene: Scene,
		Verbs: "go,light,count,read", // go, so that the gate sees every move north
	}, nil, handle)
}

// owner is whoever deploys this realm. gno test loads packages with no
// signer, and the world refuses an empty owner, so under test the room is
// testOwner's.
func owner(cur realm) address {
	if a := cur.Previous().Address(); a != "" {
		return a
	}
	return testOwner
}

// handle answers the room's verbs. It runs in the player's transaction,
// under this realm's authority; everything it changes is in its reply.
func handle(cur realm, ctx kit.Ctx) kit.Reply {
	kit.Check(ctx, cur)
	if r, ok := answer(ctx); ok {
		return r
	}
	return kit.Unknown(ctx)
}

// answer is the room's reply to ctx, and false for a verb it does not
// know. It reads nothing but ctx and writes nothing at all, so the tests
// can put it in every scene state there is.
func answer(ctx kit.Ctx) (kit.Reply, bool) {
	w := ctx.Height / Watch
	// The gear states that stand for this watch, numbered modulo 4 in Gray
	// code, so that the next watch turns or stops one gear.
	a, b := "still", "still"
	switch w % 4 {
	case 1:
		a = "turning"
	case 2:
		a, b = "turning", "turning"
	case 3:
		b = "turning"
	}
	// One pass over the scene state. A part never set shows its default:
	// lanterns out, the gate closed, the gears still.
	var on [8]bool // on[i]: lantern li shows lit
	open, g1, g2 := false, "still", "still"
	for _, kv := range ctx.Scene {
		switch kv {
		case "gate=open":
			open = true
		case "g1=turning":
			g1 = "turning"
		case "g2=turning":
			g2 = "turning"
		default:
			if len(kv) == 6 && kv[0] == 'l' && kv[1] >= '1' && kv[1] <= '7' && kv[2:] == "=lit" {
				on[kv[1]-'0'] = true
			}
		}
	}
	// k lanterns burn: the run l1..lk, if the gears show this watch.
	fresh, k := g1 == a && g2 == b, 0
	for fresh && k < 7 && on[k+1] {
		k++
	}
	watch := strconv.FormatInt(w, 10)
	mine := ctx.Flag("lit") == watch // this player lit one this watch
	ord := [8]string{"", "first", "second", "third", "fourth", "fifth", "sixth", "seventh"}

	// tidy shows out what earlier watches left lit, within the reply's
	// four scene changes. First the lantern just past the run, so that a
	// run never grows into an old flame (a reply that lights one always
	// has room for this); then the gate, which is only a picture: the
	// count decides who passes; then the other lanterns past the run,
	// nearest first.
	tidy := func(r kit.Reply) kit.Reply {
		if k < 7 && on[k+1] {
			r = r.Show("l"+strconv.Itoa(k+1), "out")
		}
		if open && k < 7 && len(r.Scene) < kit.MaxSceneSets {
			r = r.Show("gate", "closed")
		}
		for i := k + 2; i <= 7 && len(r.Scene) < kit.MaxSceneSets; i++ {
			if on[i] {
				r = r.Show("l"+strconv.Itoa(i), "out")
			}
		}
		return r
	}

	switch ctx.Verb {
	case "light":
		if mine {
			return tidy(kit.Say("You have lit a lantern this watch already. One each.")), true
		}
		if k == 7 {
			// The hall is open: a late hand still counts as one who lit.
			return kit.Say("All seven burn. You hold your flame to the seventh, and the gate knows you now.").Set("lit", watch), true
		}
		k++
		n := string(rune('0' + k))
		r := kit.Say("You light the "+ord[k]+" lantern. "+n+" of seven burn this watch.").
			Echo(ctx.Name+" lights the "+ord[k]+" lantern. "+n+" of seven burn.").Set("lit", watch)
		if !on[k] {
			r = r.Show("l"+n, "lit")
		}
		if !fresh { // the first flame of this watch: the gears move to it
			if g1 != a {
				r = r.Show("g1", a)
			}
			if g2 != b {
				r = r.Show("g2", b)
			}
		}
		if k == 7 {
			const opens = "The seventh flame catches, and the gate swings open for the seven who lit them."
			r = r.Then(opens).Echo(opens).Show("gate", "open")
		}
		return tidy(r), true
	case "go":
		exit := ctx.Arg(0)
		if !ctx.HasExit(exit) {
			break // the world says "You can't go that way."
		}
		switch {
		case exit != gate:
			return tidy(kit.Reply{}.Go(exit)), true
		case k < 7:
			return tidy(kit.Say("The gate is shut. " + string(rune('0'+k)) + " of seven lanterns burn this watch; it opens when all seven do.")), true
		case !mine:
			return kit.Say("The gate stands open, but only for those who lit a lantern this watch. Light one first: light."), true
		}
		return kit.Say("You walk through the open gate.").Echo(ctx.Name + ", who lit a lantern, walks through the gate.").Go(gate).Solve(), true
	case "count":
		left := strconv.FormatInt((w+1)*Watch-ctx.Height, 10)
		return tidy(kit.Say(string(rune('0'+k)) + " of seven lanterns burn this watch. The watch ends in " + left + " blocks.")), true
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("plaque", "lantern", "lanterns", "gate", "gear", "gears") {
			return tidy(kit.Say(plaque, names, again, watchNote)), true
		}
	}
	return kit.Reply{}, false
}
