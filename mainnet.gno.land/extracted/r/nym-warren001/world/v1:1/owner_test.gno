package world_test

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// Owners' entry points and the tip jars (§9.2).

func TestOpenAndTransfer(cur realm, t *testing.T) {
	dave, erin := kittest.Addr("dave"), kittest.Addr("erin")
	if why := register(cur, "gno.land/r/test/plaza", kit.Spec{Owner: dave, Title: "Plaza"}); why != "" {
		t.Fatalf("register plaza: %s", why)
	}
	if why := register(cur, "gno.land/r/test/nook", kit.Spec{Owner: erin, Title: "Nook"}); why != "" {
		t.Fatalf("register nook: %s", why)
	}
	setOpen := func(room string, open bool) string {
		return panics(func() { world.SetOpen(cross(cur), room, open) })
	}
	dig := func(from, dir, to string) string {
		return panics(func() { world.Dig(cross(cur), from, dir, to, "") })
	}

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code opens", setOpen("plaza", true), "call directly from a wallet")
	testing.SetRealm(testing.NewUserRealm(erin))
	wantPanic(t, "stranger opens", setOpen("plaza", true), "only the owner of plaza can do this")
	wantPanic(t, "unknown room", setOpen("nowhere", true), `no room "nowhere"`)
	wantPanic(t, "closed plaza", dig("plaza", "east", "nook"), "you can only dig from a room you own")

	// The owner need not be a player.
	testing.SetRealm(testing.NewUserRealm(dave))
	if why := setOpen("plaza", true); why != "" {
		t.Fatalf("open: %s", why)
	}
	if !strings.Contains(world.RoomJSON("plaza"), `"open":true`) {
		t.Errorf("plaza is not open: %s", world.RoomJSON("plaza"))
	}
	// Anyone may dig from an open room into a room of their own.
	testing.SetRealm(testing.NewUserRealm(erin))
	if why := dig("plaza", "east", "nook"); why != "" {
		t.Fatalf("dig from the open plaza: %s", why)
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	setOpen("plaza", false)
	testing.SetRealm(testing.NewUserRealm(erin))
	wantPanic(t, "closed again", dig("plaza", "west", "nook"), "you can only dig from a room you own")

	transfer := func(room string, to address) string {
		return panics(func() { world.TransferRoom(cross(cur), room, to) })
	}
	accept := func(room string) string {
		return panics(func() { world.AcceptRoom(cross(cur), room) })
	}
	wantPanic(t, "stranger transfers", transfer("plaza", erin), "only the owner of plaza can do this")
	wantPanic(t, "unoffered accept", accept("plaza"), "plaza has not been offered to you")
	testing.SetRealm(testing.NewUserRealm(dave))
	wantPanic(t, "bad address", transfer("plaza", address("g1nope")), `"g1nope" is not a valid address`)
	wantPanic(t, "to self", transfer("plaza", dave), "plaza is already yours")
	// A transfer is an offer: nothing changes until the new owner accepts.
	if why := transfer("plaza", tCarol); why != "" {
		t.Fatalf("offer to carol: %s", why)
	}
	if why := transfer("plaza", erin); why != "" { // replaces the offer to carol
		t.Fatalf("offer to erin: %s", why)
	}
	if world.RoomOwner("plaza") != dave || field(world.RoomJSON("plaza"), "offer") != erin.String() {
		t.Errorf("an offer changed the owner: %s", world.RoomJSON("plaza"))
	}
	wantPanic(t, "owner accepts", accept("plaza"), "plaza has not been offered to you")
	testing.SetRealm(testing.NewUserRealm(tCarol))
	wantPanic(t, "replaced offer", accept("plaza"), "plaza has not been offered to you")
	testing.SetRealm(testing.NewUserRealm(erin))
	if why := accept("plaza"); why != "" {
		t.Fatalf("accept: %s", why)
	}
	if world.RoomOwner("plaza") != erin || field(world.RoomJSON("plaza"), "offer") != "" {
		t.Errorf("plaza belongs to %s: %s", world.RoomOwner("plaza"), world.RoomJSON("plaza"))
	}
	wantPanic(t, "accept twice", accept("plaza"), "plaza has not been offered to you")
	testing.SetRealm(testing.NewUserRealm(dave))
	wantPanic(t, "former owner", setOpen("plaza", true), "only the owner of plaza can do this")
	testing.SetRealm(testing.NewUserRealm(erin))
	if why := dig("plaza", "west", "nook"); why != "" {
		t.Errorf("the new owner cannot dig: %s", why)
	}
	// An offer can be withdrawn by offering the room to oneself.
	transfer("plaza", dave)
	if why := transfer("plaza", erin); why != "" || field(world.RoomJSON("plaza"), "offer") != "" {
		t.Errorf("withdraw: %q %s", why, world.RoomJSON("plaza"))
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	wantPanic(t, "withdrawn offer", accept("plaza"), "plaza has not been offered to you")
	if j := world.JournalJSON(); !strings.Contains(j, `"type":"Transfer","attrs":{"room":"gno.land/r/test/plaza","from":"`+dave.String()+`","to":"`+erin.String()+`"}`) {
		t.Errorf("the journal lacks the transfer:\n%s", j)
	}
}

func TestTips(cur realm, t *testing.T) {
	frank, gina := kittest.Addr("frank"), kittest.Addr("gina")
	if why := register(cur, "gno.land/r/test/jarroom/v1", kit.Spec{Owner: frank, Title: "Jar Room"}); why != "" {
		t.Fatalf("register: %s", why)
	}
	worldAddr := chain.PackageAddress(self)
	jar := chain.DerivePkgSubAddr(self, "tips/jarroom")
	if got := field(world.RoomJSON("jarroom"), "jar"); got != jar.String() {
		t.Fatalf("jar %s, want %s", got, jar)
	}
	bank := banker.NewReadonlyBanker()
	tip := func(room string, sent chain.Coins) string {
		// A MsgCall's -send reaches the realm before the call runs.
		testing.IssueCoins(worldAddr, sent)
		testing.SetOriginSend(sent)
		defer testing.SetOriginSend(nil)
		return panics(func() { world.Tip(cross(cur), room) })
	}

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code tips", tip("jarroom", chain.Coins{{"ugnot", 5}}), "call directly from a wallet")
	testing.SetRealm(testing.NewUserRealm(gina))
	wantPanic(t, "no coins", tip("jarroom", nil), "a tip is ugnot attached to the call")
	wantPanic(t, "other denom", tip("jarroom", chain.Coins{{"foo", 5}}), "a tip is ugnot")
	wantPanic(t, "two denoms", tip("jarroom", chain.Coins{{"foo", 5}, {"ugnot", 5}}), "a tip is ugnot")
	wantPanic(t, "unknown room", tip("nowhere", chain.Coins{{"ugnot", 5}}), `no room "nowhere"`)

	// Gina tips without joining.
	if why := tip("jarroom", chain.Coins{{"ugnot", 500}}); why != "" {
		t.Fatalf("tip: %s", why)
	}
	if why := tip("gno.land/r/test/jarroom/v1", chain.Coins{{"ugnot", 250}}); why != "" {
		t.Fatalf("tip by path: %s", why)
	}
	if got := bank.GetCoins(jar).AmountOf("ugnot"); got != 750 {
		t.Errorf("jar holds %d ugnot, want 750", got)
	}
	if !strings.Contains(world.RoomJSON("jarroom"), `"tips":750`) {
		t.Errorf("tips: %s", world.RoomJSON("jarroom"))
	}

	claim := func(room string) string { return panics(func() { world.ClaimTips(cross(cur), room) }) }
	wantPanic(t, "stranger claims", claim("jarroom"), "only the owner of jarroom can do this")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code claims", claim("jarroom"), "call directly from a wallet")

	// A claim pays out the jar's ugnot only: coins of other denominations
	// anyone sent to the jar stay there (attack_dust).
	testing.IssueCoins(jar, chain.Coins{{"foo", 7}})
	testing.SetRealm(testing.NewUserRealm(frank))
	before := bank.GetCoins(frank).AmountOf("ugnot")
	if why := claim("jarroom"); why != "" {
		t.Fatalf("claim: %s", why)
	}
	if got := bank.GetCoins(frank); got.AmountOf("ugnot")-before != 750 || got.AmountOf("foo") != 0 {
		t.Errorf("frank holds %s after claiming", got)
	}
	if got := bank.GetCoins(jar); got.String() != "7foo" {
		t.Errorf("the jar holds %s, want 7foo", got)
	}
	wantPanic(t, "empty jar", claim("jarroom"), "the tip jar of jarroom is empty")

	// Coins attached to any other call would be stranded at the world's
	// address: refused (the abort returns them).
	testing.SetOriginSend(chain.Coins{{"ugnot", 5}})
	wantPanic(t, "coins with a claim", claim("jarroom"), "this call takes no coins; only Tip does")
	wantPanic(t, "coins with a join", panics(func() { world.Join(cross(cur), "frank") }), "this call takes no coins")
	testing.SetOriginSend(nil)
	// The count is of tips ever given, not of the jar.
	// The record shows them in GNOT.
	if out := world.Render("room/jarroom"); !strings.Contains(out, "| Tips | 0.00075 GNOT so far |") {
		t.Errorf("the record's tips:\n%s", out)
	}
	if !strings.Contains(world.RoomJSON("jarroom"), `"tips":750`) {
		t.Errorf("tips after the claim: %s", world.RoomJSON("jarroom"))
	}
}
