package world_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// Governance (§9.4): the admin governs until a policy realm it offered
// governance to accepts, then only that realm does.
//
// Under gno test the admin (the account that ran the world's init) is the
// empty address, and so is the user a test function starts as; but
// testing.SetRealm cannot set an empty address, so a test can act as the
// admin only before its first SetRealm. Hence three functions, run in this
// order: setup, the admin's part, the policy's part, each acting as the
// admin first.

var lenaGov = kittest.Addr("lena-gov")

// adminFirst skips a test that cannot play the admin.
func adminFirst(t *testing.T) {
	t.Helper()
	w := world.WorldJSON()
	if field(w, "admin") != "" || field(w, "policy") != "" {
		t.Skip("the admin is not the empty address, or a policy realm is already set")
	}
}

func TestGovernSetup(cur realm, t *testing.T) {
	for _, r := range []struct{ path, title string }{{"gno.land/r/test/gov1", "Gov One"}, {"gno.land/r/test/gov2", "Gov Two"}} {
		if why := register(cur, r.path, kit.Spec{Owner: tOwner, Title: r.title}); why != "" {
			t.Fatalf("register %s: %s", r.path, why)
		}
	}
	testing.SetRealm(testing.NewUserRealm(tOwner))
	if why := panics(func() { world.Dig(cross(cur), "threshold", "govern", "gov2", "") }); why != "" {
		t.Fatalf("dig: %s", why)
	}
	mustJoin(cur, t, lenaGov, "lenagov")
	if out := mustDo(cur, t, "go govern"); !strings.Contains(out, "== Gov Two ==") {
		t.Fatalf("go govern:\n%s", out)
	}
}

func listed(cur realm, room string, on bool) string {
	return panics(func() { world.SetListed(cross(cur), room, on) })
}

func spawnAt(cur realm, room string) string {
	return panics(func() { world.SetSpawn(cross(cur), room) })
}

func setSuccessor(cur realm, path string) string {
	return panics(func() { world.SetSuccessor(cross(cur), path) })
}

func setPolicy(cur realm, path string) string {
	return panics(func() { world.SetPolicy(cross(cur), path) })
}

func acceptPolicy(cur realm) string {
	return panics(func() { world.AcceptPolicy(cross(cur)) })
}

func acceptSuccessor(cur realm) string {
	return panics(func() { world.AcceptSuccessor(cross(cur)) })
}

func TestGovernAdmin(cur realm, t *testing.T) {
	adminFirst(t)
	// The admin, before any SetRealm.
	wantPanic(t, "unknown room", listed(cur, "nowhere", false), `no room "nowhere"`)
	if why := listed(cur, "gov1", false); why != "" {
		t.Fatalf("unlist: %s", why)
	}
	if !strings.Contains(world.RoomJSON("gov1"), `"listed":false`) {
		t.Errorf("gov1 is listed: %s", world.RoomJSON("gov1"))
	}
	wantPanic(t, "spawn unlisted", spawnAt(cur, "gov1"), "the spawn must be a listed room")
	listed(cur, "gov1", true)
	if why := spawnAt(cur, "gov1"); why != "" {
		t.Fatalf("spawn: %s", why)
	}
	wantPanic(t, "unlist spawn", listed(cur, "gov1", false), "the spawn room cannot be unlisted; set another spawn first")
	if !strings.Contains(world.RoomJSON("gov2"), `"placed":true`) {
		t.Fatalf("gov2 is not on the map: %s", world.RoomJSON("gov2"))
	}
	if why := listed(cur, "gov2", false); why != "" { // lena stands in it
		t.Fatalf("unlist gov2: %s", why)
	}
	// Unlisting takes a room off the map, freeing its cell, and its words
	// off every page.
	if !strings.Contains(world.RoomJSON("gov2"), `"x":0,"y":0,"placed":false`) {
		t.Errorf("gov2 kept its cell: %s", world.RoomJSON("gov2"))
	}
	if page := world.Render("ghost/gov2"); !strings.Contains(page, "# An unlisted room") || strings.Contains(page, "Gov Two") {
		t.Errorf("the ghost page of an unlisted room:\n%s", page)
	}
	wantPanic(t, "not a world", setSuccessor(cur, "gno.land/r/other/world/v2"), "is not a realm path under gno.land/r/nym-warren001/world/")
	wantPanic(t, "bare prefix", setSuccessor(cur, "gno.land/r/nym-warren001/world/"), "is not a realm path")
	wantPanic(t, "this world", setSuccessor(cur, self), "that is this world")
	// Handing over is an offer the named realm accepts; a new offer
	// replaces the last.
	if why := setSuccessor(cur, "gno.land/r/nym-warren001/world/v3"); why != "" {
		t.Fatalf("successor offer: %s", why)
	}
	if why := setSuccessor(cur, "gno.land/r/nym-warren001/world/v2"); why != "" {
		t.Fatalf("successor offer replaced: %s", why)
	}
	for _, bad := range []string{"gno.land/e/g1abc/run", "gno.land/r/Test/x", "gno.land/r/test/x#sub", "gno.land/r/test//x", "gno.land/r/test/x/", "gno.land/p/test/x", "gno.land/r/test/a b", "gno.land/r/"} {
		wantPanic(t, "policy "+bad, setPolicy(cur, bad), "is not a realm path under gno.land/r/")
	}
	wantPanic(t, "policy is the world", setPolicy(cur, self), "that is this world")
	if why := setPolicy(cur, "gno.land/r/test/early"); why != "" {
		t.Fatalf("policy offer: %s", why)
	}
	if w := world.WorldJSON(); field(w, "policy") != "" || field(w, "successor") != "" ||
		field(w, "offeredPolicy") != "gno.land/r/test/early" || field(w, "offeredSuccessor") != "gno.land/r/nym-warren001/world/v2" {
		t.Errorf("offers are not in effect yet: %s", w)
	}

	// Nobody else governs before a policy.
	const notAdmin = "only the admin, from a wallet, can do this until a policy realm is set"
	testing.SetRealm(testing.NewUserRealm(tOwner))
	wantPanic(t, "stranger lists", listed(cur, "gov1", false), notAdmin)
	wantPanic(t, "stranger spawns", spawnAt(cur, "threshold"), notAdmin)
	wantPanic(t, "stranger succeeds", setSuccessor(cur, "gno.land/r/nym-warren001/world/v9"), notAdmin)
	wantPanic(t, "stranger sets policy", setPolicy(cur, "gno.land/r/test/stewards"), notAdmin)
	wantPanic(t, "a user accepts", acceptPolicy(cur), "only the realm SetPolicy named can accept governance")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/stewards"))
	wantPanic(t, "code before a policy", listed(cur, "gov1", false), notAdmin)
	wantPanic(t, "code not offered", acceptPolicy(cur), "only the realm SetPolicy named can accept governance")

	// Only the world offered the succession can take it, once.
	wantPanic(t, "a stranger succeeds", acceptSuccessor(cur), "only the world SetSuccessor named can accept")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/nym-warren001/world/v3"))
	wantPanic(t, "a replaced offer", acceptSuccessor(cur), "only the world SetSuccessor named can accept")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/nym-warren001/world/v2"))
	if why := acceptSuccessor(cur); why != "" {
		t.Fatalf("accept the succession: %s", why)
	}
	wantPanic(t, "accept twice", acceptSuccessor(cur), "only the world SetSuccessor named can accept")

	// An unlisted room cannot be dug into; newcomers arrive at the new
	// spawn; a player in a room unlisted under them is sent to spawn the
	// next time they act.
	testing.SetRealm(testing.NewUserRealm(tOwner))
	wantPanic(t, "dig into unlisted", panics(func() { world.Dig(cross(cur), "gov1", "back", "gov2", "") }), "gov2 is not listed")
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("newbie")))
	if out := world.Join(cross(cur), "newbie"); !strings.Contains(out, "== Gov One ==") {
		t.Errorf("a newcomer did not arrive in gov1:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(lenaGov))
	out := mustDo(cur, t, "look")
	if !strings.HasPrefix(out, "The way you came has closed behind you. You find yourself in Gov One.\n== Gov One ==") {
		t.Errorf("look in an unlisted room:\n%s", out)
	}
	if w := world.WorldJSON(); field(w, "spawn") != "gno.land/r/test/gov1" || field(w, "successor") != "gno.land/r/nym-warren001/world/v2" || field(w, "offeredSuccessor") != "" {
		t.Errorf("WorldJSON = %s", w)
	}
}

func TestGovernPolicy(cur realm, t *testing.T) {
	adminFirst(t)
	// The admin, before any SetRealm: the spawn back to the Threshold, then
	// an offer to a policy realm (replacing the offer to early). Until the
	// realm accepts, the admin still governs. (That the admin is out of
	// governance for good once it does is the suite's TestPolicyRealm,
	// where the policy realm accepts without a SetRealm.)
	if why := spawnAt(cur, "threshold"); why != "" {
		t.Fatalf("spawn back: %s", why)
	}
	if why := setPolicy(cur, "gno.land/r/test/stewards"); why != "" {
		t.Fatalf("policy: %s", why)
	}
	if why := listed(cur, "gov1", true); why != "" {
		t.Errorf("the admin, before the policy accepts: %s", why)
	}
	const notOffered = "only the realm SetPolicy named can accept governance"
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/early"))
	wantPanic(t, "a replaced offer", acceptPolicy(cur), notOffered)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/stewards"))
	if why := acceptPolicy(cur); why != "" {
		t.Fatalf("the policy accepts: %s", why)
	}
	wantPanic(t, "accept twice", acceptPolicy(cur), notOffered)

	const notPolicy = "only the policy realm gno.land/r/test/stewards can do this"
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/impostor"))
	wantPanic(t, "another realm", listed(cur, "gov2", true), notPolicy)
	testing.SetRealm(testing.NewUserRealm(tOwner))
	wantPanic(t, "a user", listed(cur, "gov2", true), notPolicy)
	wantPanic(t, "a user offers", setPolicy(cur, "gno.land/r/test/mine"), notPolicy)

	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/stewards"))
	if why := listed(cur, "gov2", true); why != "" {
		t.Fatalf("the policy lists: %s", why)
	}
	if why := spawnAt(cur, "gov2"); why != "" {
		t.Fatalf("the policy sets the spawn: %s", why)
	}
	if why := spawnAt(cur, "threshold"); why != "" {
		t.Fatalf("the policy sets the spawn back: %s", why)
	}
	wantPanic(t, "successor once", setSuccessor(cur, "gno.land/r/nym-warren001/world/v3"), "the successor is already set")
	// The policy hands over to another, which accepts.
	if why := setPolicy(cur, "gno.land/r/test/stewards/v2"); why != "" {
		t.Fatalf("hand over: %s", why)
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/stewards/v2"))
	wantPanic(t, "not accepted yet", listed(cur, "gov2", false), notPolicy)
	if why := acceptPolicy(cur); why != "" {
		t.Fatalf("the new policy accepts: %s", why)
	}
	if why := listed(cur, "gov2", false); why != "" {
		t.Errorf("the new policy cannot list: %s", why)
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/stewards"))
	wantPanic(t, "former policy", listed(cur, "gov2", true), "only the policy realm gno.land/r/test/stewards/v2 can do this")

	// Under a policy, a room without code (scenery) is listed at once; a
	// room with a handler or describe func waits, unlisted, for the policy
	// (the suite's TestPolicyRealm, with a real room).
	if why := register(cur, "gno.land/r/test/gov3", kit.Spec{Owner: tOwner, Title: "Gov Three"}); why != "" {
		t.Fatalf("register gov3: %s", why)
	}
	if !strings.Contains(world.RoomJSON("gov3"), `"listed":true`) {
		t.Errorf("scenery registered unlisted: %s", world.RoomJSON("gov3"))
	}

	// The journal records it all, in order (the governance ring holds the
	// last RulingsSize acts: the first unlisting of gov1 has left it).
	j := world.JournalJSON()
	prev := -1
	for _, want := range []string{
		`"type":"Dig","attrs":{"from":"` + self + `","dir":"govern","to":"gno.land/r/test/gov2"}`,
		`"type":"Listed","attrs":{"room":"gno.land/r/test/gov1","listed":"true"}`,
		`"type":"Spawn","attrs":{"room":"gno.land/r/test/gov1"}`,
		`"type":"Listed","attrs":{"room":"gno.land/r/test/gov2","listed":"false"}`,
		`"type":"SuccessorOffer","attrs":{"successor":"gno.land/r/nym-warren001/world/v2"}`,
		`"type":"PolicyOffer","attrs":{"policy":"gno.land/r/test/early"}`,
		`"type":"Successor","attrs":{"successor":"gno.land/r/nym-warren001/world/v2"}`,
		`"type":"Spawn","attrs":{"room":"` + self + `"}`,
		`"type":"PolicyOffer","attrs":{"policy":"gno.land/r/test/stewards"}`,
		`"type":"Policy","attrs":{"policy":"gno.land/r/test/stewards"}`,
		`"type":"Listed","attrs":{"room":"gno.land/r/test/gov2","listed":"true"}`,
		`"type":"Policy","attrs":{"policy":"gno.land/r/test/stewards/v2"}`,
		`"type":"Register","attrs":{"room":"gno.land/r/test/gov3","slug":"gov3","owner":"` + tOwner.String() + `","listed":"true"}`,
	} {
		i := strings.Index(j[prev+1:], want)
		if i < 0 {
			t.Errorf("the journal lacks, or has out of order, %s\n%s", want, j)
			continue
		}
		prev += 1 + i
	}
	if w := world.WorldJSON(); field(w, "policy") != "gno.land/r/test/stewards/v2" || field(w, "spawn") != self || field(w, "offeredPolicy") != "" {
		t.Errorf("WorldJSON = %s", w)
	}

	// A builder digging and undigging between rooms of their own turns
	// the building ring over, but cannot push the record of governance
	// out of sight: it is a ring of its own.
	testing.SetRealm(testing.NewUserRealm(tOwner))
	for i := 0; i < world.JournalSize/2+1; i++ {
		world.Dig(cross(cur), "gov1", "churn", "gov3", "")
		world.Undig(cross(cur), "gov1", "churn")
	}
	j = world.JournalJSON()
	if strings.Contains(j, `"dir":"govern"`) {
		t.Errorf("the building ring did not turn:\n%s", j)
	}
	for _, want := range []string{
		`"type":"Listed","attrs":{"room":"gno.land/r/test/gov1","listed":"true"}`,
		`"type":"Spawn","attrs":{"room":"gno.land/r/test/gov1"}`,
		`"type":"Policy","attrs":{"policy":"gno.land/r/test/stewards/v2"}`,
	} {
		if !strings.Contains(j, want) {
			t.Errorf("churn pushed out %s", want)
		}
	}
}
