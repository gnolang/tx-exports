// Package vault is the Keystone Vault, whose three seals open for things made in more and more realms, the last two only for realms built outside this namespace.
package vault

import (
	"strconv"
	"strings"

	"gno.land/p/nym-warren001/kit/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const (
	// home is the namespace the Warren's own rooms are deployed under. The
	// second and third seals count only realms outside it: rooms that
	// other builders deployed.
	home = "gno.land/r/nym-warren001/"
	// testOwner owns the room under gno test only (see owner): the key the
	// launch rooms are deployed with. If you copy this room, put your own
	// address here.
	testOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
	// plaque is set in the floor: what each seal asks.
	plaque = "Set in the floor: THE FIRST SEAL OPENS FOR THINGS MADE IN THREE REALMS. THE SECOND, FOR TWO REALMS BUILT " +
		"OUTSIDE gno.land/r/nym-warren001. THE THIRD, FOR FOUR. (present what you carry)"
)

func init(cur realm) {
	if world.RoomOwner(cur.PkgPath()) != "" {
		return // a second init, under gno test only
	}
	world.RegisterRoom(cross(cur), kit.Spec{
		Owner: owner(cur),
		Title: "The Keystone Vault",
		Blurb: "A round vault under three seal-stones, cold and dim. Each seal answers to things made in other rooms, " +
			"read by the realm that made them: the first wants three realms, the second and third want realms that builders " +
			"outside the Warren's own namespace have deployed. A plaque is set in the floor. Present what you carry.",
		// The stones start dim; the first player to open a seal wakes its
		// stone for everyone. One seal opens per command, so a command makes
		// at most one scene change.
		Scene: "bg=stone;floor=tile;light=torch@2,0;light=t2:torch@9,0;prop=s1:crystal@4,2;prop=s2:crystal@6,2;" +
			"prop=s3:crystal@8,2;prop=altar@6,4;light=candle@4,5;light=c2:candle@8,5",
		Verbs: "present,read",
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
	// The realms behind what the player carries, this room's seals left
	// out, and how many of them are outside home. An item's issuer is the
	// world's stamp, which no room can forge. (Counted here rather than in
	// a function: a top-level function whose signature names kit.ItemRef
	// costs every command some 100k gas more to load.)
	var realms []string
	outside := 0
next:
	for _, it := range ctx.Held {
		if it.Issuer == ctx.Room {
			continue
		}
		for _, r := range realms {
			if r == it.Issuer {
				continue next
			}
		}
		realms = append(realms, it.Issuer)
		if !strings.HasPrefix(it.Issuer, home) {
			outside++
		}
	}
	open := 0 // seals this player has opened, kept in the world as their flag
	if f := ctx.Flag("seals"); f != "" {
		open = int(f[0] - '0')
	}
	carried := "You carry things made in " + count(len(realms), "realm") + ", " + count(outside, "realm") + " of them outside gno.land/r/nym-warren001."
	switch ctx.Verb {
	case "present", "show", "offer", "hold":
		if ctx.Verb != "present" && !ctx.Mentions("seal", "seals", "stone", "stones", "everything", "all", "things") {
			break
		}
		switch {
		case open == 3:
			return kit.Say("All three seals stand open for you.")
		case open == 0 && len(realms) < 3:
			return kit.Say(carried, "The first seal wants things made in three realms. The Star Chart's three rooms each make one.")
		case open == 1 && outside < 2:
			return kit.Say(carried, "The second seal wants things made in two realms outside gno.land/r/nym-warren001, which other builders deploy. "+
				"It stays shut until such rooms exist and you carry what they make. The signpost in the portal hall tells a builder how.")
		case open == 2 && outside < 4:
			return kit.Say(carried, "The third seal wants things made in four realms outside gno.land/r/nym-warren001. "+
				"It stays shut until there are that many, and you carry what they make.")
		}
		// One seal per command: each grants an item and may wake a stone,
		// and three at once would store over 0.4 GNOT of deposit in one
		// reply.
		stone := "s" + strconv.Itoa(open+1)
		var r kit.Reply
		switch open {
		case 0:
			r = kit.Say(carried, "The first seal grinds open. A copper seal is yours.").
				Give("seal", "copper seal", "Opened by "+ctx.Name+" with things made in three realms.")
		case 1:
			r = kit.Say(carried, "The second seal grinds open. A silver seal is yours.").
				Give("seal", "silver seal", "Opened by "+ctx.Name+" with things from two realms outside the Warren's namespace.")
		default:
			r = kit.Say(carried, "The third seal grinds open. A gold seal is yours, and the vault is open.").
				Give("seal", "gold seal", "Opened by "+ctx.Name+" with things from four realms outside the Warren's namespace.").
				Solve()
		}
		r = r.Set("seals", strconv.Itoa(open+1)).Echo(ctx.Name + " presents what they carry, and a seal grinds open.")
		if ctx.State(stone) != "glow" {
			// The first player ever to open this seal wakes its stone.
			r = r.Then("Its stone wakes and begins to glow, for everyone.").Show(stone, "glow")
		}
		return r
	case "read", "examine":
		if len(ctx.Args) == 0 || ctx.Mentions("plaque", "floor") {
			return kit.Say(plaque)
		}
		if ctx.Mentions("seal", "seals", "stone", "stones", "crystal", "crystals") {
			return kit.Say("You have opened "+count(open, "seal")+" of three. "+carried, plaque)
		}
	}
	return kit.Unknown(ctx)
}

// count is "1 realm", "3 realms".
func count(n int, what string) string {
	if n == 1 {
		return "1 " + what
	}
	return strconv.Itoa(n) + " " + what + "s"
}
