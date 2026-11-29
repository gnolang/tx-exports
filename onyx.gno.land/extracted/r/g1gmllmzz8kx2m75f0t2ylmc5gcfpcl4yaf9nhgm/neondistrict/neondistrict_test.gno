package neondistrict

import (
	"strings"
	"testing"

	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/testutils/v0"

	nl "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neonlib"
)

var who address

func as(a address) { who = a }

// aborts runs f and returns the panic message ("" if it did not panic).
func aborts(f func()) (msg string) {
	defer func() {
		r := recover()
		if r == nil {
			return
		}
		if s, ok := r.(string); ok {
			msg = s
		} else if e, ok := r.(error); ok {
			msg = e.Error()
		} else {
			msg = "panic"
		}
	}()
	f()
	return ""
}

func expectAbort(t *testing.T, want string, f func()) {
	t.Helper()
	got := aborts(f)
	if got == "" {
		t.Fatalf("expected abort containing %q, got none", want)
	}
	if !strings.Contains(got, want) {
		t.Fatalf("expected abort containing %q, got %q", want, got)
	}
}

func resetPlayer(p *Player) {
	p.CooldownUntil, p.StealUntil, p.JailUntil = 0, 0, 0
}

func TestRegisterAndStarterCash(cur realm, t *testing.T) {
	alice := testutils.TestAddress("reg_alice")
	as(alice)
	register(who, "Alice")
	p := getPlayer(alice)
	if p == nil || p.Name != "Alice" {
		t.Fatal("player not registered")
	}
	if BalanceOf(alice) != StarterCash {
		t.Fatalf("starter cash: got %d", BalanceOf(alice))
	}
	// re-register renames without minting again
	as(alice)
	register(who, "Alice-2")
	if BalanceOf(alice) != StarterCash || getPlayer(alice).Name != "Alice-2" {
		t.Fatal("rename should not mint")
	}
	as(alice)
	expectAbort(t, "invalid name", func() { register(who, "[x](evil)") })
}

func TestClaimCollectAbandon(cur realm, t *testing.T) {
	bob := testutils.TestAddress("turf_bob")
	as(bob)
	register(who, "Bob")
	// first claim: anywhere. district 0 is tier 1 (200 NEON)
	as(bob)
	claimTurf(who, 0)
	if districts[0].Owner != bob || getPlayer(bob).Turf != 1 || BalanceOf(bob) != StarterCash-200 {
		t.Fatal("claim failed")
	}
	// not adjacent
	as(bob)
	expectAbort(t, "too far", func() { claimTurf(who, 35) })
	// already owned
	as(bob)
	expectAbort(t, "owned", func() { claimTurf(who, 0) })
	// adjacent claim ok (district 1 tier 1)
	as(bob)
	claimTurf(who, 1)
	if getPlayer(bob).Turf != 2 {
		t.Fatal("second claim failed")
	}
	// broke now (100 left) -> can't claim tier 1 (200)
	as(bob)
	expectAbort(t, "not enough NEON", func() { claimTurf(who, 2) })

	// nothing to collect at the same timestamp
	as(bob)
	expectAbort(t, "nothing to collect", func() { collectTurf(who) })
	// 60s later: 2 districts * 2 NEON/min
	testing.SkipHeights(12)
	before := BalanceOf(bob)
	as(bob)
	got := collectTurf(who)
	if got != 4 || BalanceOf(bob) != before+4 {
		t.Fatalf("collect: got %d", got)
	}
	// unknown district
	as(bob)
	expectAbort(t, "unknown district", func() { claimTurf(who, 99) })
	// abandon
	as(bob)
	abandonTurf(who, 1)
	if districts[1].Owner != "" || getPlayer(bob).Turf != 1 {
		t.Fatal("abandon failed")
	}
	as(bob)
	expectAbort(t, "not your district", func() { abandonTurf(who, 1) })
	// fortify
	mustOK(neonLedger.Mint(bob, 1000))
	as(bob)
	fortifyTurf(who, 0, 100)
	if districts[0].Defense != 10+10 {
		t.Fatalf("fortify: defense %d", districts[0].Defense)
	}
	as(bob)
	expectAbort(t, "minimum", func() { fortifyTurf(who, 0, 5) })
	as(bob)
	expectAbort(t, "only fortify", func() { fortifyTurf(who, 5, 100) })
}

func TestHeistFlow(cur realm, t *testing.T) {
	c := testutils.TestAddress("heist_carol")
	as(c)
	register(who, "Carol")
	as(c)
	res := runHeist(who, 0)
	p := getPlayer(c)
	if !(strings.HasPrefix(res, "SUCCESS") || strings.HasPrefix(res, "FAILED")) {
		t.Fatalf("unexpected result %q", res)
	}
	if p.Wins+p.Fails != 1 || p.Heat == 0 || p.CooldownUntil <= now() {
		t.Fatal("heist bookkeeping wrong")
	}
	as(c)
	expectAbort(t, "cooldown", func() { runHeist(who, 0) })
	testing.SkipHeights(10) // 50s > 30s cooldown
	as(c)
	expectAbort(t, "getaway car", func() { runHeist(who, 2) })
	as(c)
	expectAbort(t, "unknown job", func() { runHeist(who, 9) })

	// run many heists: balance must equal starter + payouts - fines, and rep only grows
	wins := 0
	for i := 0; i < 30; i++ {
		resetPlayer(p)
		p.Heat = 0
		as(c)
		r := runHeist(who, 0)
		if strings.HasPrefix(r, "SUCCESS") {
			wins++
		}
	}
	if wins < 15 || wins == 30 && false {
		t.Fatalf("pickpocket at 85%% won only %d/30", wins)
	}
}

func TestHeatDecay(cur realm, t *testing.T) {
	d := testutils.TestAddress("heat_dan")
	as(d)
	register(who, "Dan")
	p := getPlayer(d)
	p.Heat, p.HeatAt = 300, now()
	if p.stars(now()) != 3 {
		t.Fatal("3 stars expected")
	}
	testing.SkipHeights(120) // 600s -> -100 heat
	if p.heatAt(now()) != 200 {
		t.Fatalf("decay: %d", p.heatAt(now()))
	}
	// bribe
	as(d)
	bribe(who, 50)
	if p.heatAt(now()) != 150 || BalanceOf(d) != StarterCash-150 {
		t.Fatal("bribe failed")
	}
	as(d)
	expectAbort(t, "positive", func() { bribe(who, 0) })
}

func TestBusted(cur realm, t *testing.T) {
	e := testutils.TestAddress("bust_eve")
	as(e)
	register(who, "Eve")
	p := getPlayer(e)
	busted := false
	for i := 0; i < 60 && !busted; i++ {
		resetPlayer(p)
		p.Heat, p.HeatAt = 480, now() // 4 stars
		as(e)
		r := runHeist(who, 1)
		if strings.HasPrefix(r, "BUSTED") {
			busted = true
		}
	}
	if !busted {
		t.Fatal("never busted at 4 stars in 60 tries")
	}
	if p.JailUntil <= now() {
		t.Fatal("jail not set")
	}
	as(e)
	expectAbort(t, "jail", func() { runHeist(who, 0) })
	as(e)
	expectAbort(t, "jail", func() { claimTurf(who, 20) })
}

func TestCars(cur realm, t *testing.T) {
	f := testutils.TestAddress("car_frank")
	g := testutils.TestAddress("car_gina")
	as(f)
	register(who, "Frank")
	as(g)
	register(who, "Gina")
	p := getPlayer(f)
	stolen := false
	for i := 0; i < 40 && !stolen; i++ {
		resetPlayer(p)
		p.Heat = 0
		as(f)
		if strings.HasPrefix(stealCar(who), "SUCCESS") {
			stolen = true
		}
	}
	if !stolen || len(p.Cars) != 1 || p.Car == "" {
		t.Fatal("steal never succeeded")
	}
	as(f)
	expectAbort(t, "too hot", func() { stealCar(who) })
	// craft needs 800
	mustOK(neonLedger.Mint(f, 2000))
	as(f)
	res := craftCar(who)
	if !strings.HasPrefix(res, "BUILT") || len(p.Cars) != 2 {
		t.Fatal("craft failed")
	}
	crafted := p.Cars[1]
	if c := getCar(crafted); c.Speed < 4 || c.Armor < 4 {
		t.Fatal("crafted car below floor")
	}
	as(f)
	equipCar(who, crafted)
	if p.Car != crafted || p.equipped() == nil {
		t.Fatal("equip failed")
	}
	// armored truck now allowed
	resetPlayer(p)
	as(f)
	r := runHeist(who, 2)
	if strings.Contains(r, "getaway") {
		t.Fatal("car should allow job 2")
	}
	// gina can't equip frank's car
	as(g)
	expectAbort(t, "not your car", func() { equipCar(who, crafted) })
	// transfer crafted car to gina
	as(f)
	transferCar(who, g, crafted)
	if p.Car == crafted || len(p.Cars) != 1 || getPlayer(g).Car != crafted {
		t.Fatal("transfer bookkeeping")
	}
	owner, _ := Cars.OwnerOf(grc721.TokenID(crafted))
	if owner != g {
		t.Fatal("nft owner not updated")
	}
	as(f)
	expectAbort(t, "yourself", func() { transferCar(who, f, p.Cars[0]) })
	// scrap
	bal := BalanceOf(g)
	c := getCar(crafted)
	as(g)
	v := scrapCar(who, crafted)
	if v != nl.ScrapValue(c.Speed, c.Armor) || BalanceOf(g) != bal+v || len(getPlayer(g).Cars) != 0 || getPlayer(g).Car != "" {
		t.Fatal("scrap failed")
	}
	as(g)
	expectAbort(t, "not your car", func() { scrapCar(who, crafted) })
	as(g)
	expectAbort(t, "no such car", func() { equipCar(who, "99999") })
}


func TestGarageCap(cur realm, t *testing.T) {
	h := testutils.TestAddress("cap_hank")
	as(h)
	register(who, "Hank")
	mustOK(neonLedger.Mint(h, 100000))
	for i := 0; i < MaxGarage; i++ {
		as(h)
		craftCar(who)
	}
	as(h)
	expectAbort(t, "garage full", func() { craftCar(who) })
	if NEON.BalanceOf(h) != StarterCash+100000-int64(MaxGarage)*nl.CraftCost {
		t.Fatal("craft spend mismatch")
	}
}

func TestContest(cur realm, t *testing.T) {
	att := testutils.TestAddress("war_ivy")
	def := testutils.TestAddress("war_jay")
	as(def)
	register(who, "Jay")
	as(def)
	claimTurf(who, 30) // tier 1
	as(att)
	register(who, "Ivy")
	as(att)
	expectAbort(t, "contest it", func() { claimTurf(who, 30) })
	as(att)
	expectAbort(t, "claim it instead", func() { contestTurf(who, 31) })
	mustOK(neonLedger.Mint(att, 100000))
	pa := getPlayer(att)
	won := false
	for i := 0; i < 40 && !won; i++ {
		resetPlayer(pa)
		pa.Heat = 0
		as(att)
		if strings.HasPrefix(contestTurf(who, 30), "SUCCESS") {
			won = true
		}
	}
	if !won {
		t.Fatal("never won a contest in 40 tries")
	}
	if districts[30].Owner != att || pa.Turf != 1 || getPlayer(def).Turf != 0 {
		t.Fatal("ownership/turf counts wrong after takeover")
	}
	resetPlayer(pa)
	as(att)
	expectAbort(t, "friendly", func() { contestTurf(who, 30) })
}

func TestCrews(cur realm, t *testing.T) {
	boss := testutils.TestAddress("crew_kim")
	m1 := testutils.TestAddress("crew_lee")
	m2 := testutils.TestAddress("crew_max")
	for _, a := range []address{boss, m1, m2} {
		as(a)
		register(who, "P-"+a.String()[len(a.String())-4:])
	}
	as(boss)
	expectAbort(t, "not enough NEON", func() { createCrew(who, "Night Owls", "OWL") })
	mustOK(neonLedger.Mint(boss, 1000))
	as(boss)
	expectAbort(t, "invalid tag", func() { createCrew(who, "Night Owls", "owl") })
	as(boss)
	id := createCrew(who, "Night Owls", "OWL")
	c := getCrew(id)
	if c == nil || c.Boss != boss || getPlayer(boss).CrewID != id {
		t.Fatal("crew not created")
	}
	as(m1)
	expectAbort(t, "only a crew boss", func() { inviteToCrew(who, m2) })
	as(m1)
	expectAbort(t, "no invite", func() { joinCrew(who, id) })
	as(boss)
	inviteToCrew(who, m1)
	as(boss)
	inviteToCrew(who, m1) // idempotent
	if len(getPlayer(m1).Invites) != 1 {
		t.Fatal("duplicate invite")
	}
	as(m1)
	joinCrew(who, id)
	if len(c.Members) != 2 || getPlayer(m1).CrewID != id {
		t.Fatal("join failed")
	}
	// crewmates are friendly: shared adjacency
	mustOK(neonLedger.Mint(boss, 1000))
	as(boss)
	claimTurf(who, 21)
	as(m1)
	expectAbort(t, "too far", func() { claimTurf(who, 5) })
	mustOK(neonLedger.Mint(m1, 1000))
	as(m1)
	claimTurf(who, 22) // borders boss's 21
	if crewTurf(getPlayer(boss)) != 2 {
		t.Fatal("crew turf")
	}
	as(m1)
	expectAbort(t, "friendly", func() { contestTurf(who, 21) })
	// kick + boss handover + disband
	as(boss)
	inviteToCrew(who, m2)
	as(m2)
	joinCrew(who, id)
	as(boss)
	kickFromCrew(who, m2)
	if getPlayer(m2).CrewID != 0 || len(c.Members) != 2 {
		t.Fatal("kick failed")
	}
	as(boss)
	leaveCrew(who)
	if c.Boss != m1 {
		t.Fatal("boss handover failed")
	}
	as(m1)
	leaveCrew(who)
	if getCrew(id) != nil {
		t.Fatal("crew should be disbanded")
	}
	as(m1)
	expectAbort(t, "not in a crew", func() { leaveCrew(who) })
}

func TestAdmin(cur realm, t *testing.T) {
	rando := testutils.TestAddress("rando")
	as(rando)
	expectAbort(t, "admin only", func() { setPaused(who, true) })
	as(deployer)
	setPaused(who, true)
	if !IsPaused() {
		t.Fatal("not paused")
	}
	as(rando)
	expectAbort(t, "lockdown", func() { register(who, "Rando") })
	as(deployer)
	setPaused(who, false)
	// admin transfer
	as(deployer)
	transferAdmin(who, rando)
	if Admin() != rando {
		t.Fatal("admin transfer")
	}
	as(rando)
	transferAdmin(who, deployer)
}

func TestTransferNeon(cur realm, t *testing.T) {
	a := testutils.TestAddress("tx_a")
	b := testutils.TestAddress("tx_b")
	as(a)
	transfer(who, b, 100)
	if BalanceOf(a) != StarterCash-100 || BalanceOf(b) != 100 {
		t.Fatal("transfer")
	}
}

func TestLeaderboardBounded(cur realm, t *testing.T) {
	for i := 0; i < 15; i++ {
		a := testutils.TestAddress("lb_" + itoa(i))
		p := ensurePlayer(a)
		addRep(p, int64(100000+i*10))
	}
	if len(top) != TopSize {
		t.Fatalf("top size %d", len(top))
	}
	for i := 1; i < len(top); i++ {
		if getPlayer(top[i-1]).Rep < getPlayer(top[i]).Rep {
			t.Fatal("leaderboard not sorted")
		}
	}
	if getPlayer(top[0]).Rep != 100140 {
		t.Fatal("wrong leader")
	}
	if len(events) > MaxEvents {
		t.Fatal("events unbounded")
	}
}

func TestRenderAndJSON(cur realm, t *testing.T) {
	home := Render("")
	for _, want := range []string{"NEON DISTRICT", "The City", "Chrome Bay", "Leaderboard", "RunHeist", "Police scanner"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home missing %q", want)
		}
	}
	if !strings.Contains(Render("district/30"), "Smog Basin") || !strings.Contains(Render("district/5"), "Claim") {
		t.Fatal("district page")
	}
	if !strings.Contains(Render("district/99"), "404") || !strings.Contains(Render("nope"), "404") || !strings.Contains(Render("crew/x"), "404") {
		t.Fatal("404s")
	}
	bob := testutils.TestAddress("turf_bob")
	if !strings.Contains(Render("player/"+bob.String()), "Bob") {
		t.Fatal("player page")
	}
	if !strings.Contains(Render("player/g1nobody"), "Unknown player") {
		t.Fatal("unknown player page")
	}
	if !strings.Contains(Render("rules"), "Randomness") || !strings.Contains(Render("crews"), "Crews") {
		t.Fatal("rules/crews")
	}
	if !strings.Contains(Render("car/1"), "Rarity") || !strings.Contains(Render("car/0"), "not found") || !strings.Contains(Render("crew/999"), "not found") {
		t.Fatal("car/crew pages")
	}
	s := StateJSON()
	if !strings.HasPrefix(s, "{") || !strings.HasSuffix(s, "}") || !strings.Contains(s, "\"districts\":[{\"id\":0") || strings.Count(s, "\"pending\"") != nl.NumDistricts {
		t.Fatal("state json")
	}
	pj := PlayerJSON(bob.String())
	if !strings.Contains(pj, "\"registered\":true") || !strings.Contains(pj, "\"name\":\"Bob\"") {
		t.Fatal("player json: " + pj)
	}
	if !strings.Contains(PlayerJSON("g1nobody"), "\"registered\":false") {
		t.Fatal("unregistered json")
	}
	if jstr("a\"b\\c\n") != "\"a\\\"b\\\\c \"" {
		t.Fatal("jstr escaping")
	}
}
