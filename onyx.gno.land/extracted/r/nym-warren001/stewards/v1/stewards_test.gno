package stewards_test

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kittest/v1"
	latecomer "gno.land/r/nym-warren001/fixtures/latecomer/v1"
	stewards "gno.land/r/nym-warren001/stewards/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// The council against the real world, in order: the admin offers
// governance and the stewards take office; they grow to three and govern
// two of three; they list a room that registered unlisted while they were
// in office, and the world's own refusals reach them unchanged; the
// council changes without ever becoming unable to act.
//
// Under gno test the world's admin and the stewards' first member (the
// account that ran each init) are both the empty address, which is also
// the user a test function starts as and which testing.SetRealm cannot
// set. So each function can act as that account only before its first
// SetRealm, and the functions share their state in this order (as the
// world's govern_test.gno and the attack suite's TestPolicyRealm do).

const (
	self   = "gno.land/r/nym-warren001/stewards/v1"
	author = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s") // the fixtures' owner

	notSteward = "stewards: only a steward can do this"
)

var (
	alice   = kittest.Addr("alice")
	bob     = kittest.Addr("bob")
	carol   = kittest.Addr("carol")
	dave    = kittest.Addr("dave")
	erin    = kittest.Addr("erin")
	mallory = kittest.Addr("mallory")
)

// user is the realm of a wallet call from a. (testing.SetRealm sets the
// realm of the frame that calls it, so it is called in each test function,
// never in a helper.)
var user = testing.NewUserRealm

// try runs f and returns what it panicked with, or "ok".
func try(f func()) string {
	switch v := revive(f).(type) {
	case nil:
		return "ok"
	case string:
		return v
	case error:
		return v.Error()
	}
	return "panic"
}

func propose(cur realm, kind, target, reason string) (int, string) {
	id := 0
	why := try(func() { id = stewards.Propose(cross(cur), kind, target, reason) })
	return id, why
}

func approve(cur realm, id int) string { return try(func() { stewards.Approve(cross(cur), id) }) }

func cancel(cur realm, id int) string { return try(func() { stewards.Cancel(cross(cur), id) }) }

// field returns the string value of "key":"..." in a JSON text.
func field(js, key string) string {
	at := `"` + key + `":"`
	i := strings.Index(js, at)
	if i < 0 {
		return ""
	}
	rest := js[i+len(at):]
	return rest[:strings.Index(rest, `"`)]
}

func want(t *testing.T, what, got, wanted string) {
	t.Helper()
	if !strings.Contains(got, wanted) {
		t.Errorf("%s: got %q, want %q", what, got, wanted)
	}
}

// mustPropose proposes and fails the test on a refusal.
func mustPropose(cur realm, t *testing.T, kind, target, reason string) int {
	t.Helper()
	id, why := propose(cur, kind, target, reason)
	if why != "ok" {
		t.Fatalf("propose %s %s: %s", kind, target, why)
	}
	return id
}

func mustApprove(cur realm, t *testing.T, id int) {
	t.Helper()
	if why := approve(cur, id); why != "ok" {
		t.Fatalf("approve #%d: %s", id, why)
	}
}

func listed(room string) bool { return strings.Contains(world.RoomJSON(room), `"listed":true`) }

func TestTakeOffice(cur realm, t *testing.T) {
	if w := world.WorldJSON(); field(w, "admin") != "" || field(w, "policy") != "" {
		t.Skip("the admin is not the empty address, or a policy realm is already set")
	}
	// As the admin, who is also the only steward (threshold 1: a proposal
	// is done at once). Before the offer, the world refuses, and its
	// refusal is the answer: nothing is recorded.
	_, why := propose(cur, "accept", "", "take office")
	want(t, "accept before the offer", why, "warren: only the realm SetPolicy named can accept governance")
	if page := stewards.Render(""); !strings.Contains(page, "**Not in office.**") || !strings.Contains(page, "None yet.") {
		t.Errorf("a refused act left a trace:\n%s", page)
	}
	if why := try(func() { world.SetPolicy(cross(cur), self) }); why != "ok" {
		t.Fatalf("the admin offers: %s", why)
	}
	want(t, "offered", stewards.Render(""), "**Offered office.**")
	if id := mustPropose(cur, t, "accept", "", "The admin offered governance; the council takes it."); id != 1 {
		t.Errorf("the first act is #%d", id)
	}
	if field(world.WorldJSON(), "policy") != self {
		t.Fatalf("not in office: %s", world.WorldJSON())
	}
	want(t, "the admin is out", try(func() { world.SetListed(cross(cur), "threshold", true) }),
		"warren: only the policy realm "+self+" can do this")

	// Targets are checked before anyone approves.
	for _, c := range []struct{ kind, target, reason, refusal string }{
		{"promote", "x", "r", `unknown kind "promote"; kinds are list, unlist, spawn`},
		{"addmember", strings.ToUpper(alice.String()), "r", "is not a valid address in lower case"},
		{"addmember", "", "r", `"" is not a valid address`},
		{"removemember", mallory.String(), "r", "is not a steward"},
		{"threshold", "2", "r", "a threshold is a number from 1 to 1"},
		{"threshold", "0", "r", "a threshold is a number from 1 to 1"},
		{"accept", "x", "r", "accept takes no target"},
		{"policy", self, "r", "that is this realm"},
		{"policy", "gno.land/r/Test/x", "r", "is not a realm path under gno.land/r/"},
		{"successor", "gno.land/r/other/world/v2", "r", "is not a realm path under gno.land/r/nym-warren001/world/"},
		{"successor", "gno.land/r/nym-warren001/world/", "r", "is not a realm path"},
		{"list", "nowhere", "r", `there is no room "nowhere"`},
		{"addmember", alice.String(), "", "give a reason"},
		{"addmember", alice.String(), "​​ ", "give a reason"},
		{"addmember", alice.String(), strings.Repeat("r", 201), "a reason is at most 200 bytes"},
	} {
		_, why := propose(cur, c.kind, c.target, c.reason)
		if !strings.HasPrefix(why, "stewards: ") {
			t.Errorf("%s %s: %q", c.kind, c.target, why)
		}
		want(t, c.kind+" "+c.target, why, c.refusal)
	}

	for _, m := range []address{alice, bob, carol} {
		mustPropose(cur, t, "addmember", m.String(), "A steward the community chose.")
	}
	_, why = propose(cur, "addmember", alice.String(), "again")
	want(t, "add twice", why, "is already a steward")
	mustPropose(cur, t, "removemember", "", "The deployer hands the seat over to the three.")
	_, why = propose(cur, "threshold", "2", "the deployer is gone")
	want(t, "a former steward", why, notSteward)

	testing.SetRealm(user(alice))
	mustPropose(cur, t, "threshold", "2", "Two of three from now on.")
	page := stewards.Render("")
	for _, s := range []string{
		"**In office.**", "3 stewards; an act needs 2 approvals:", "- `" + alice.String() + "`",
		"**#6 · threshold 2**", "**#2 · addmember `" + alice.String() + "`**",
		"**#1 · accept the governance the world offered** · approved by ", // the empty address, shown as nothing
		"· The admin offered governance; the council takes it.\n\n## How listing works",
		"## Open proposals\n\nNone.",
	} {
		want(t, "page", page, s)
	}
	if strings.Index(page, "#6 · threshold") > strings.Index(page, "#1 · accept") {
		t.Errorf("acts are not newest first:\n%s", page)
	}
}

func TestListing(cur realm, t *testing.T) {
	_, why := propose(cur, "list", "threshold", "no longer a steward")
	want(t, "the empty address", why, notSteward)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	_, why = propose(cur, "list", "threshold", "a realm")
	want(t, "code", why, "stewards: call directly from a wallet")
	testing.SetRealm(user(mallory))
	_, why = propose(cur, "list", "threshold", "a stranger")
	want(t, "a stranger", why, notSteward)
	testing.SetRealm(user(alice))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	_, why = propose(cur, "list", "threshold", "coins")
	want(t, "coins", why, "stewards: this call takes no coins")
	testing.SetOriginSend(nil)

	// A room with code that registers while the stewards govern waits,
	// unlisted: nobody can dig a way into it.
	testing.SetOriginCaller(author)
	testing.SetRealm(user(author))
	if why := try(func() { latecomer.Register(cross(cur)) }); why != "ok" {
		t.Fatalf("register: %s", why)
	}
	if listed("latecomer") {
		t.Fatalf("registered listed: %s", world.RoomJSON("latecomer"))
	}
	want(t, "dig into unlisted", try(func() { world.Dig(cross(cur), "threshold", "east", "latecomer", "west") }), "warren: latecomer is not listed")

	// One steward is not enough.
	testing.SetRealm(user(alice))
	id := mustPropose(cur, t, "list", "latecomer", "Read its code: one verb, and its handler stores nothing.")
	if listed("latecomer") {
		t.Fatalf("listed on one approval")
	}
	want(t, "approve twice", approve(cur, id), "stewards: you have already approved #7")
	testing.SetRealm(user(bob))
	_, why = propose(cur, "list", "gno.land/r/nym-warren001/fixtures/latecomer/v1", "the same room by path")
	want(t, "the same proposal", why, "stewards: #7 already proposes this; approve it instead")
	want(t, "unknown proposal", approve(cur, 99), "stewards: there is no open proposal #99")
	testing.SetRealm(user(mallory))
	want(t, "a stranger approves", approve(cur, id), notSteward)
	page := stewards.Render("")
	for _, s := range []string{
		"**#7 · list [latecomer](/r/nym-warren001/world/v1:ghost/latecomer) ([code](/r/nym-warren001/fixtures/latecomer/v1$source))**",
		"approvals 1 of 2: `" + alice.String()[:6] + "…",
		"[Approve #7](/r/nym-warren001/stewards/v1$help&func=Approve&id=7)",
		"[Cancel](/r/nym-warren001/stewards/v1$help&func=Cancel&id=7)",
	} {
		want(t, "open proposal", page, s)
	}

	// The second approval lists it, in the same transaction.
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	if !listed("latecomer") {
		t.Fatalf("not listed after two approvals: %s", world.RoomJSON("latecomer"))
	}
	want(t, "approve a done act", approve(cur, id), "stewards: there is no open proposal #7")
	testing.SetRealm(user(author))
	if why := try(func() { world.Dig(cross(cur), "threshold", "east", "latecomer", "west") }); why != "ok" {
		t.Fatalf("dig into the listed room: %s", why)
	}
	world.Join(cross(cur), "author")
	want(t, "walk in", world.Do(cross(cur), "e"), "== Lamplighter's Nook ==")
	want(t, "its verb", world.Do(cross(cur), "light"), "You light a lamp.")

	// The world's refusal is the answer, and the approval that met it
	// is not recorded.
	testing.SetRealm(user(alice))
	id = mustPropose(cur, t, "unlist", "threshold", "A test of the world's own rule.")
	testing.SetRealm(user(bob))
	want(t, "unlist the spawn", approve(cur, id), "warren: the spawn room cannot be unlisted; set another spawn first")
	want(t, "cancel another's", cancel(cur, id), "stewards: only the steward who proposed #8 can cancel it")
	want(t, "still one approval", stewards.Render(""), "approvals 1 of 2: `"+alice.String()[:6])
	testing.SetRealm(user(alice))
	if why := cancel(cur, id); why != "ok" {
		t.Errorf("cancel: %s", why)
	}

	// The spawn moves and comes back; the succession is offered.
	id = mustPropose(cur, t, "spawn", "latecomer", "A trial spawn.")
	testing.SetRealm(user(carol))
	mustApprove(cur, t, id)
	if field(world.WorldJSON(), "spawn") != "gno.land/r/nym-warren001/fixtures/latecomer/v1" {
		t.Errorf("spawn: %s", world.WorldJSON())
	}
	id = mustPropose(cur, t, "spawn", "threshold", "Back to the Threshold.")
	testing.SetRealm(user(alice))
	mustApprove(cur, t, id)
	id = mustPropose(cur, t, "successor", "gno.land/r/nym-warren001/world/v2", "World v2 is reviewed.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	if field(world.WorldJSON(), "offeredSuccessor") != "gno.land/r/nym-warren001/world/v2" {
		t.Errorf("successor offer: %s", world.WorldJSON())
	}

	// A proposal expires after Lifetime blocks; the next proposal drops it.
	id = mustPropose(cur, t, "unlist", "latecomer", "To expire.")
	testing.SkipHeights(stewards.Lifetime)
	testing.SetRealm(user(alice))
	want(t, "expired", approve(cur, id), " expired at height ")
	want(t, "shown expired", stewards.Render(""), "  - expired at height ")
	id = mustPropose(cur, t, "unlist", "latecomer", "Proposed again.")
	if strings.Contains(stewards.Render(""), "To expire.") {
		t.Errorf("the expired proposal was not dropped")
	}
	if why := cancel(cur, id); why != "ok" {
		t.Errorf("cancel: %s", why)
	}

	// A steward's words are escaped: no links, HTML, mentions or math.
	id = mustPropose(cur, t, "unlist", "latecomer", "<b>x</b> [y](javascript:z) @all $1$ |a| ‮evil")
	page = stewards.Render("")
	want(t, "escaped", page, `reason: \<b\>x\</b\> \[y\]\(javascript:z\) \@all \$1\$ \|a\| evil`)
	cancel(cur, id)
}

func TestCouncil(cur realm, t *testing.T) {
	// alice, bob, carol; 2 of 3.
	testing.SetRealm(user(alice))
	_, why := propose(cur, "threshold", "4", "too many")
	want(t, "threshold over the council", why, "a threshold is a number from 1 to 3")
	id := mustPropose(cur, t, "addmember", dave.String(), "Dave joins.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	testing.SetRealm(user(alice))
	id = mustPropose(cur, t, "threshold", "3", "Three of four.")
	testing.SetRealm(user(carol))
	mustApprove(cur, t, id)

	// A steward who is removed takes their approvals along.
	testing.SetRealm(user(alice))
	x := mustPropose(cur, t, "addmember", erin.String(), "Erin joins.")
	testing.SetRealm(user(carol))
	mustApprove(cur, t, x) // 2 of 3
	testing.SetRealm(user(alice))
	id = mustPropose(cur, t, "removemember", carol.String(), "Carol steps down.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	testing.SetRealm(user(dave))
	mustApprove(cur, t, id) // carol is out; 3 of 3 remain
	testing.SetRealm(user(carol))
	want(t, "carol is out", approve(cur, x), notSteward)
	testing.SetRealm(user(bob))
	mustApprove(cur, t, x) // alice and bob: 2 of 3, carol's no longer counts
	if strings.Contains(stewards.Render(""), "- `"+erin.String()+"`") {
		t.Fatalf("erin joined on a removed steward's approval")
	}
	testing.SetRealm(user(dave))
	mustApprove(cur, t, x)
	want(t, "erin joined", stewards.Render(""), "4 stewards; an act needs 3 approvals:\n\n- `"+alice.String()+"`\n- `"+bob.String()+"`\n- `"+dave.String()+"`\n- `"+erin.String()+"`")

	// The council can never be left unable to act: two removals that are
	// fine alone are refused together, when the second is done.
	testing.SetRealm(user(alice))
	a := mustPropose(cur, t, "removemember", erin.String(), "One.")
	b := mustPropose(cur, t, "removemember", dave.String(), "Two.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, a)
	mustApprove(cur, t, b)
	testing.SetRealm(user(dave))
	mustApprove(cur, t, a) // 3 stewards, threshold 3
	want(t, "second removal", approve(cur, b), "stewards: removing "+dave.String()+" would leave fewer stewards than the threshold (3); lower it first")
	testing.SetRealm(user(alice))
	_, why = propose(cur, "removemember", bob.String(), "too few")
	want(t, "removal up front", why, "would leave fewer stewards than the threshold")

	// Lowering the threshold lets a proposal with enough approvals be
	// done by approving it again.
	id = mustPropose(cur, t, "threshold", "2", "Two of three.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	testing.SetRealm(user(dave))
	mustApprove(cur, t, id)
	testing.SetRealm(user(alice))
	mustApprove(cur, t, b) // alice and bob had approved; 2 of 2 needed
	want(t, "dave removed", stewards.Render(""), "2 stewards; an act needs 2 approvals:")

	// Bounds: four open proposals a steward, nine stewards.
	ids := []int{}
	for _, s := range []string{"s1", "s2", "s3", "s4"} {
		ids = append(ids, mustPropose(cur, t, "addmember", kittest.Addr(s).String(), "A candidate."))
	}
	_, why = propose(cur, "addmember", kittest.Addr("s5").String(), "one too many")
	want(t, "open cap", why, "stewards: too many open proposals")
	testing.SetRealm(user(bob))
	for _, id := range ids {
		mustApprove(cur, t, id)
	}
	for _, s := range []string{"s5", "s6", "s7"} {
		id := mustPropose(cur, t, "addmember", kittest.Addr(s).String(), "A candidate.")
		testing.SetRealm(user(alice))
		mustApprove(cur, t, id)
		testing.SetRealm(user(bob))
	}
	_, why = propose(cur, "addmember", kittest.Addr("s8").String(), "a tenth")
	want(t, "council cap", why, "stewards: the council is full (9)")

	// No group of stewards can fill the open slots: with the eight others
	// at four open proposals each, alice still has four of her own.
	others := []address{bob}
	for _, s := range []string{"s1", "s2", "s3", "s4", "s5", "s6", "s7"} {
		others = append(others, kittest.Addr(s))
	}
	filler := make([][]int, len(others))
	for i, o := range others {
		testing.SetRealm(user(o))
		for j := 0; j < stewards.MaxEach; j++ {
			filler[i] = append(filler[i], mustPropose(cur, t, "policy", "gno.land/r/junk/p"+strconv.Itoa(i)+"x"+strconv.Itoa(j), "Filler."))
		}
	}
	testing.SetRealm(user(alice))
	mine := []int{}
	for j := 0; j < stewards.MaxEach; j++ {
		mine = append(mine, mustPropose(cur, t, "policy", "gno.land/r/alice/p"+strconv.Itoa(j), "Mine."))
	}
	_, why = propose(cur, "policy", "gno.land/r/alice/p9", "a fifth")
	want(t, "alice's own cap", why, "stewards: too many open proposals")

	// A removed steward's open proposals close with them (nobody else could
	// cancel them), and the removal itself closes as approved, even when it
	// was proposed last and the others were before it in the list, and even
	// when the steward proposed their own removal.
	want(t, "only the proposer cancels", cancel(cur, filler[7][0]), "stewards: only the steward who proposed")
	cancel(cur, mine[3])
	out := mustPropose(cur, t, "removemember", others[7].String(), "s7 has left.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, out)
	testing.SetRealm(user(others[6]))
	cancel(cur, filler[6][3])
	self := mustPropose(cur, t, "removemember", others[6].String(), "I am stepping down.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, self)
	page := stewards.Render("")
	openList := page[:strings.Index(page, "## Recent acts")]
	for _, gone := range []int{out, self, filler[7][0], filler[7][3], filler[6][0], filler[6][2]} {
		if strings.Contains(openList, "**#"+strconv.Itoa(gone)+" · ") {
			t.Errorf("#%d is still open after its steward was removed:\n%s", gone, page)
		}
		want(t, "closed #"+strconv.Itoa(gone), approve(cur, gone), "stewards: there is no open proposal #"+strconv.Itoa(gone))
	}
	want(t, "seven left", page, "7 stewards; an act needs 2 approvals:")
	for _, open := range []int{mine[0], mine[2], filler[0][0], filler[5][3]} {
		want(t, "still open", openList, "**#"+strconv.Itoa(open)+" · policy")
	}

	// The rest withdraw their proposals for TestHandOver.
	for i, o := range others[:6] {
		testing.SetRealm(user(o))
		for _, id := range filler[i] {
			cancel(cur, id)
		}
	}
	testing.SetRealm(user(alice))
	for _, id := range mine[:3] {
		cancel(cur, id)
	}
	want(t, "none open", stewards.Render(""), "## Open proposals\n\nNone.")
}

func TestHandOver(cur realm, t *testing.T) {
	// The council (alice, bob and five candidates; 2 of 7) offers
	// governance to another realm, withdraws the offer, offers it again;
	// once that realm accepts, the council is out of office and the world
	// refuses its acts.
	const next = "gno.land/r/test/council2"
	testing.SetRealm(user(alice))
	id := mustPropose(cur, t, "policy", next, "Council two is reviewed and ready.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	if field(world.WorldJSON(), "offeredPolicy") != next {
		t.Fatalf("offer: %s", world.WorldJSON())
	}
	id = mustPropose(cur, t, "policy", "", "Not yet after all.")
	testing.SetRealm(user(alice))
	mustApprove(cur, t, id)
	if field(world.WorldJSON(), "offeredPolicy") != "" {
		t.Fatalf("withdrawal: %s", world.WorldJSON())
	}
	want(t, "withdrawal recorded", stewards.Render(""), "**#"+strconv.Itoa(id)+" · policy: withdraw the offer**")
	id = mustPropose(cur, t, "policy", next, "Now.")
	testing.SetRealm(user(bob))
	mustApprove(cur, t, id)
	testing.SetRealm(testing.NewCodeRealm(next))
	if why := try(func() { world.AcceptPolicy(cross(cur)) }); why != "ok" {
		t.Fatalf("council two accepts: %s", why)
	}
	want(t, "out of office", stewards.Render(""), "**Out of office.** The world is governed by [gno.land/r/test/council2](/r/test/council2).")
	testing.SetRealm(user(alice))
	id = mustPropose(cur, t, "unlist", "latecomer", "Too late.")
	testing.SetRealm(user(bob))
	want(t, "an act out of office", approve(cur, id), "warren: only the policy realm "+next+" can do this")
}
