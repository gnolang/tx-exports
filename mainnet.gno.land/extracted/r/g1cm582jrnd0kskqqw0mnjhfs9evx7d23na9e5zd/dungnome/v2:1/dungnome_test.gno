package dungnome

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1cm582jrnd0kskqqw0mnjhfs9evx7d23na9e5zd/dungnome/floorkit"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	agent = testutils.TestAddress("agent")
	boss  = testutils.TestAddress("boss")
)

// reset puts global state back to a fresh deploy with only the quiz floors.
// Note: SetRealm must be called in the test function itself, never in a
// helper (it only applies to the calling frame).
func reset() {
	heroes = avl.NewTree()
	bindings = avl.NewTree()
	totalClears = 0
	paused = false
	admin = ownable.NewWithAddress(boss)
	floorsByID = avl.NewTree()
	tower = nil
	initQuizFloors()
}

func packPath(id string) string { return packPrefix + id }
func realmOf(a address, name string) string { return "gno.land/r/" + a.String() + "/" + name }

// fakeTrial is a floor pack stand-in: it passes the string "ok".
type fakeTrial struct {
	id         string
	act, order int
}

func (t fakeTrial) Info() floorkit.Info {
	return floorkit.Info{
		ID: t.id, Title: "Fake " + t.id, Concept: "testing", Act: t.act, Order: t.order, XP: 100,
		Format: floorkit.FormatTodo, Starter: "import \"" + floorkit.CorePlaceholder + "\"",
	}
}

func (t fakeTrial) Run(cur realm, hero string, solution any) string {
	if s, ok := solution.(string); ok && s == "ok" {
		return ""
	}
	return "bad solution"
}

// ---------------- Act I ----------------

func TestQuizFloorsInOrder(t *testing.T) {
	reset()
	uassert.Equal(t, "o1 o2 o3 o4", strings.Join(FloorIDs(), " "))
}

func TestEnterCreatesHeroAndClearsO1(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	uassert.True(t, Cleared(alice, "o1"))
	uassert.Equal(t, quizXP, XP(alice))
	Enter(cross(cur)) // entering again changes nothing
	uassert.Equal(t, quizXP, XP(alice))
	uassert.Equal(t, 1, HeroCount())
}

func TestEnterFromRealmRejected(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(realmOf(alice, "proxy")))
	uassert.AbortsWithMessage(t, cur, "call Enter directly from your wallet", func() {
		Enter(cross(cur))
	})
}

func TestAnswerFlow(cur realm, t *testing.T) {
	reset()
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	h := heroOrNil(alice.String())

	// floors unlock in order
	uassert.AbortsWithMessage(t, cur, "floor locked: clear O2 first", func() {
		Answer(cross(cur), "o3", strconv.FormatInt(h.EnteredAt, 10))
	})
	uassert.AbortsWithMessage(t, cur, "wrong answer", func() {
		Answer(cross(cur), "o2", "not-my-rune")
	})
	Answer(cross(cur), "o2", runeWord(alice.String()))
	Answer(cross(cur), "o3", " "+strconv.FormatInt(h.EnteredAt, 10)+" ") // spaces are trimmed
	Answer(cross(cur), "o4", strconv.Itoa(forge(forgeNumber(alice.String()))))
	uassert.Equal(t, 4*quizXP, XP(alice))
	uassert.Equal(t, "already cleared", Answer(cross(cur), "o4", "whatever"))
}

// A hero cannot reuse someone else's proof: answers are per address.
func TestAnswerIsPersonal(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Enter(cross(cur))
	uassert.NotEqual(t, runeWord(alice.String()), runeWord(bob.String()))
	uassert.AbortsWithMessage(t, cur, "wrong answer", func() {
		Answer(cross(cur), "o2", runeWord(alice.String()))
	})
}

func TestAnswerNeedsHero(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "enter the dungeon first: call Enter from your wallet", func() {
		Answer(cross(cur), "o2", "x")
	})
}

func TestForgeMatchesSnippet(t *testing.T) {
	// Same loop as the snippet players run with `gno test`.
	x := 1234
	for i := 0; i < 12; i++ {
		x = (x*x + 7) % 99991
	}
	uassert.Equal(t, x, forge(1234))
	n := forgeNumber(alice.String())
	uassert.True(t, n >= 1000 && n <= 9999)
}

// ---------------- Registry ----------------

func TestRegisterFloor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(packPath("f1")))
	RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	testing.SetRealm(testing.NewCodeRealm(packPath("f5")))
	RegisterFloor(cross(cur), fakeTrial{"f5", 3, 1})
	testing.SetRealm(testing.NewCodeRealm(packPath("f2")))
	RegisterFloor(cross(cur), fakeTrial{"f2", 2, 2})
	uassert.Equal(t, "o1 o2 o3 o4 f1 f2 f5", strings.Join(FloorIDs(), " "))

	fv := Floors()[4]
	uassert.Equal(t, "code", fv.Kind)
	uassert.Equal(t, packPath("f1"), fv.Pack)
	uassert.Equal(t, "import \""+realmPath+"\"", fv.Starter) // placeholder filled in
}

func TestRegisterFloorGuards(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(realmOf(alice, "floors/f1")))
	uassert.AbortsWithMessage(t, cur, "only floor packs under "+packPrefix+" may register", func() {
		RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	})
	testing.SetRealm(testing.NewCodeRealm(packPath("f2")))
	uassert.AbortsWithMessage(t, cur, `floor id "f1" must match the pack path (f2)`, func() {
		RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	})
	testing.SetRealm(testing.NewCodeRealm(packPath("o1")))
	uassert.AbortsWithMessage(t, cur, "cannot replace quiz floor o1", func() {
		RegisterFloor(cross(cur), fakeTrial{"o1", 1, 1})
	})
}

// A fixed checker can replace a pack (…/floors/f1/v2) and keeps the stats.
func TestRegisterFloorUpgradeKeepsStats(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(packPath("f1")))
	RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	mustFloor("f1").Clears = 7
	testing.SetRealm(testing.NewCodeRealm(packPath("f1/v2")))
	RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	uassert.Equal(t, 7, mustFloor("f1").Clears)
	uassert.Equal(t, packPath("f1/v2"), mustFloor("f1").pack)
	uassert.Equal(t, 5, len(FloorIDs()))
}

// ---------------- Submit ----------------

func TestSubmitFlow(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(packPath("f1")))
	RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})

	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	h := heroOrNil(alice.String())
	Answer(cross(cur), "o2", runeWord(alice.String()))
	Answer(cross(cur), "o3", strconv.FormatInt(h.EnteredAt, 10))
	Answer(cross(cur), "o4", strconv.Itoa(forge(forgeNumber(alice.String()))))

	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(realmOf(alice, "quest")))
	uassert.AbortsWithMessage(t, cur, "o2 is a quiz floor: answer it with Answer from your wallet", func() {
		Submit(cross(cur), "o2", "ok")
	})
	uassert.AbortsWithMessage(t, cur, "trial failed: bad solution", func() {
		Submit(cross(cur), "f1", "nope")
	})
	uassert.Equal(t, "cleared f1", Submit(cross(cur), "f1", "ok"))
	uassert.Equal(t, 4*quizXP+100+firstBloodXP, XP(alice))
	uassert.Equal(t, alice.String(), mustFloor("f1").FirstBlood)
	uassert.Equal(t, "already cleared", Submit(cross(cur), "f1", "ok"))
}

// Act II opens right after O1 (skip path); later floors still go in order.
func TestSkipPathAndLocks(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(packPath("f1")))
	RegisterFloor(cross(cur), fakeTrial{"f1", 2, 1})
	testing.SetRealm(testing.NewCodeRealm(packPath("f2")))
	RegisterFloor(cross(cur), fakeTrial{"f2", 2, 2})
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(realmOf(alice, "quest")))
	uassert.AbortsWithMessage(t, cur, "floor locked: clear F1 first", func() {
		Submit(cross(cur), "f2", "ok")
	})
	uassert.Equal(t, "cleared f1", Submit(cross(cur), "f1", "ok")) // O2-O4 skipped
	uassert.Equal(t, "cleared f2", Submit(cross(cur), "f2", "ok"))
	uassert.False(t, Cleared(alice, "o2"))
}

func TestSubmitRejectsWallet(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "submit from your own deployed realm", func() {
		Submit(cross(cur), "f1", "ok")
	})
}

func TestSubmitRejectsForeignNamespace(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm(realmOf(bob, "quest")))
	uassert.AbortsContains(t, cur, "must be the signer", func() {
		Submit(cross(cur), "f1", "ok")
	})
}

func TestSubmitRejectsNameNamespace(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/alice/quest"))
	uassert.AbortsContains(t, cur, "address namespace", func() {
		Submit(cross(cur), "f1", "ok")
	})
}

// ---------------- Familiar ----------------

func TestFamiliar(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	uassert.AbortsWithMessage(t, cur, "that agent has not bound itself to you: run BindFamiliar from the agent first", func() {
		AcceptFamiliar(cross(cur), agent)
	})

	testing.SetRealm(testing.NewUserRealm(agent))
	uassert.AbortsWithMessage(t, cur, "an agent cannot be its own hero: use a separate key for the agent", func() {
		BindFamiliar(cross(cur), agent)
	})
	BindFamiliar(cross(cur), alice)

	// bob cannot claim alice's agent
	testing.SetRealm(testing.NewUserRealm(bob))
	Enter(cross(cur))
	uassert.AbortsContains(t, cur, "has not bound itself to you", func() {
		AcceptFamiliar(cross(cur), agent)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	AcceptFamiliar(cross(cur), agent)
	uassert.Equal(t, agent.String(), FamiliarOf(alice))
	uassert.Equal(t, quizXP+familiarXP, XP(alice))
	AcceptFamiliar(cross(cur), agent) // bonus is paid once
	uassert.Equal(t, quizXP+familiarXP, XP(alice))
}

func TestFamiliarFromRealmRejected(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(agent)
	testing.SetRealm(testing.NewCodeRealm(realmOf(agent, "bot")))
	uassert.AbortsWithMessage(t, cur, "call BindFamiliar directly from your wallet", func() {
		BindFamiliar(cross(cur), alice)
	})
}

// ---------------- Admin, levels ----------------

func TestPause(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "caller is not owner", func() { SetPaused(cross(cur), true) })

	testing.SetRealm(testing.NewUserRealm(boss))
	SetPaused(cross(cur), true)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "the dungeon is closed for maintenance", func() { Enter(cross(cur)) })
}

func TestLevels(t *testing.T) {
	uassert.Equal(t, 1, levelFor(0))
	uassert.Equal(t, 1, levelFor(149))
	uassert.Equal(t, 2, levelFor(150))
	uassert.Equal(t, 4, levelFor(999))
	uassert.Equal(t, 5, levelFor(1000))
	uassert.Equal(t, 6, levelFor(1599))
	uassert.Equal(t, 7, levelFor(1600))
	uassert.Equal(t, 7, levelFor(5000))
	uassert.Equal(t, len(levelThresholds), len(levelNames))
	uassert.Equal(t, len(levelThresholds), len(heroImgs()))
	uassert.Equal(t, len(levelThresholds), len(levelSprites))
}

// ---------------- API and pages ----------------

func TestHeroCardDefaults(t *testing.T) {
	reset()
	v := HeroCard(bob)
	uassert.False(t, v.Exists)
	uassert.Equal(t, 1, v.Level)
	uassert.Equal(t, 150, v.NextLevelXP)
	uassert.Equal(t, forgeNumber(bob.String()), v.ForgeNumber)
}

func TestHallOrder(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Enter(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Enter(cross(cur))
	Answer(cross(cur), "o2", runeWord(bob.String()))
	hall := Hall(10)
	uassert.Equal(t, 2, len(hall))
	uassert.Equal(t, bob.String(), hall[0].Addr)
}

func TestRenderPages(cur realm, t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "Act I · The Workshop"))
	uassert.True(t, strings.Contains(home, "The Familiar's Den"))

	uassert.True(t, strings.Contains(Render("rune/"+alice.String()), runeWord(alice.String())))
	uassert.True(t, strings.Contains(Render("rune/nope"), "is not a valid address"))
	uassert.True(t, strings.Contains(Render("floor/o4"), "func Forge(n int) int"))
	uassert.True(t, strings.Contains(Render("hero/"+bob.String()), "has not entered"))
	uassert.True(t, strings.Contains(Render("familiar"), "go install github.com/gnoverse/gno-mcp/cmd/gnomcp@latest"))

	// text from the URL is sanitized
	nf := Render("<script>x</script>")
	uassert.False(t, strings.Contains(nf, "<script>"))
	uassert.True(t, strings.Contains(nf, "Lost in the dungeon"))
}

// ---------------- Guided projects ----------------

type projectTrial struct{ steps int }

func (p projectTrial) Info() floorkit.Info {
	steps := make([]floorkit.Step, p.steps)
	for i := range steps {
		steps[i] = floorkit.Step{Title: "Step " + strconv.Itoa(i+1), Lesson: "Do it."}
	}
	return floorkit.Info{ID: "p2", Title: "Project", Act: 2, Order: 9, XP: 250, Format: floorkit.FormatProject, Steps: steps}
}

func (projectTrial) Run(cur realm, hero string, solution any) string { return "" }

func TestProjectFloor(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(packPath("p2")))
	uassert.AbortsWithMessage(t, cur, "a project has 2-8 steps", func() {
		RegisterFloor(cross(cur), projectTrial{1})
	})
	RegisterFloor(cross(cur), projectTrial{3})
	v := Floors()[4]
	uassert.Equal(t, "project", v.Format)
	uassert.Equal(t, 3, len(v.Steps))
	uassert.Equal(t, "Step 2", v.Steps[1].Title)
	uassert.True(t, strings.Contains(Render("floor/p2"), "### Step 3 · Step 3"))
}

// ---------------- Certificates ----------------

func TestClaimCertificate(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "enter the tower first: call Enter", func() {
		ClaimCertificate(cross(cur), "act1")
	})
	Enter(cross(cur))
	uassert.AbortsWithMessage(t, cur, "clear O2, O3, O4 first", func() {
		ClaimCertificate(cross(cur), "act1")
	})
	uassert.AbortsWithMessage(t, cur, "Act II · The Inner Halls has no floors yet", func() {
		ClaimCertificate(cross(cur), "act2")
	})
	uassert.AbortsWithMessage(t, cur, `unknown certificate "act9"; use act1, act2, act3 or builder`, func() {
		ClaimCertificate(cross(cur), "act9")
	})

	h := heroOrNil(alice.String())
	Answer(cross(cur), "o2", runeWord(alice.String()))
	Answer(cross(cur), "o3", strconv.FormatInt(h.EnteredAt, 10))
	Answer(cross(cur), "o4", strconv.Itoa(forge(forgeNumber(alice.String()))))
	uassert.Equal(t, "certificate act1:"+alice.String(), ClaimCertificate(cross(cur), "act1"))
	uassert.AbortsWithMessage(t, cur, "you already hold the Act I · The Workshop certificate", func() {
		ClaimCertificate(cross(cur), "act1")
	})

	cs := Certificates(alice)
	uassert.True(t, cs[0].Held)
	uassert.False(t, cs[1].Held)
	uassert.True(t, strings.Contains(Render("hero/"+alice.String()), "📜 **Act I · The Workshop**"))
}

func TestClaimCertificateFromRealmRejected(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewCodeRealm(realmOf(alice, "quest")))
	uassert.AbortsWithMessage(t, cur, "call ClaimCertificate directly from your wallet", func() {
		ClaimCertificate(cross(cur), "act1")
	})
}
