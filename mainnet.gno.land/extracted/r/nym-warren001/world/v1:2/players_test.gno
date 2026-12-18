package world_test

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// Players' entry points (§9.2): Flag, DeclareResident, Leave.

func TestFlag(cur realm, t *testing.T) {
	hank, shadyOwner := kittest.Addr("hank"), kittest.Addr("shady-owner")
	if why := register(cur, "gno.land/r/test/shady", kit.Spec{Owner: shadyOwner, Title: "Shady Room"}); why != "" {
		t.Fatalf("register: %s", why)
	}
	flag := func(room, reason string) string {
		return panics(func() { world.Flag(cross(cur), room, reason) })
	}
	testing.SetRealm(testing.NewUserRealm(hank))
	wantPanic(t, "not joined", flag("shady", "spam"), "join first")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code flags", flag("shady", "spam"), "call directly from a wallet")

	// A player may flag a room they never entered, once.
	mustJoin(cur, t, hank, "hank")
	wantPanic(t, "unknown room", flag("nowhere", "spam"), `no room "nowhere"`)
	if why := flag("shady", "  spam\x07 and \"worse\"  "); why != "" {
		t.Fatalf("flag: %s", why)
	}
	wantPanic(t, "twice", flag("gno.land/r/test/shady", "again"), "you have already flagged shady")
	if got := world.FlagsJSON("shady"); !strings.HasPrefix(got, `[{"h":`) || !strings.HasSuffix(got, `"name":"hank","reason":"spam and \"worse\""}]`) {
		t.Errorf("FlagsJSON = %s", got)
	}
	if world.FlagsJSON("nowhere") != "null" || world.FlagsJSON("threshold") != "[]" {
		t.Errorf("FlagsJSON of an unknown or unflagged room")
	}

	// The ring keeps the last FlagRing reports; the count goes on.
	for i := 0; i < world.FlagRing; i++ {
		name := "flagger" + strconv.Itoa(i)
		mustJoin(cur, t, chain.PackageAddress("gno.land/r/flaggers/"+name), name)
		if why := flag("shady", "reason "+strconv.Itoa(i)); why != "" {
			t.Fatalf("flag %d: %s", i, why)
		}
	}
	got := world.FlagsJSON("shady")
	if strings.Count(got, `"name":`) != world.FlagRing || strings.Contains(got, "hank") ||
		!strings.Contains(got, `"name":"flagger0","reason":"reason 0"`) || !strings.HasSuffix(got, `"reason":"reason 31"}]`) {
		t.Errorf("FlagsJSON after the ring turned = %s", got)
	}
	if !strings.Contains(world.RoomJSON("shady"), `"flags":33`) {
		t.Errorf("flag count: %s", world.RoomJSON("shady"))
	}

	// Flagging a room is not visiting it: hank's first visit counts him as
	// a unique.
	testing.SetRealm(testing.NewUserRealm(shadyOwner))
	if why := panics(func() { world.Dig(cross(cur), "shady", "out", "threshold", "") }); why != "" {
		t.Fatalf("dig out of shady: %s", why)
	}
	// The Threshold is open: the owner of shady may dig into it from there.
	if why := panics(func() { world.Dig(cross(cur), "threshold", "shady", "shady", "") }); why != "" {
		t.Fatalf("dig into shady: %s", why)
	}
	if !strings.Contains(world.RoomJSON("shady"), `"visits":0,"uniques":0`) {
		t.Errorf("shady before a visit: %s", world.RoomJSON("shady"))
	}
	testing.SetRealm(testing.NewUserRealm(hank))
	if out := mustDo(cur, t, "go shady"); !strings.Contains(out, "== Shady Room ==") {
		t.Fatalf("go shady:\n%s", out)
	}
	if !strings.Contains(world.RoomJSON("shady"), `"visits":1,"uniques":1`) {
		t.Errorf("shady after hank's first visit: %s", world.RoomJSON("shady"))
	}
	mustDo(cur, t, "out")
	mustDo(cur, t, "go shady")
	if !strings.Contains(world.RoomJSON("shady"), `"visits":2,"uniques":1`) {
		t.Errorf("shady after a second visit: %s", world.RoomJSON("shady"))
	}
	wantPanic(t, "still flagged", flag("shady", "again"), "you have already flagged shady")

	// The account is what flagged, not the player: leaving and joining
	// again does not make a second flag.
	if why := panics(func() { world.Leave(cross(cur)) }); why != "" {
		t.Fatalf("leave: %s", why)
	}
	mustJoin(cur, t, hank, "hank")
	wantPanic(t, "flag after rejoining", flag("shady", "again"), "you have already flagged shady")
	if !strings.Contains(world.RoomJSON("shady"), `"flags":33`) {
		t.Errorf("flag count after a refused flag: %s", world.RoomJSON("shady"))
	}
}

func TestResident(cur realm, t *testing.T) {
	ivy, jack := kittest.Addr("ivy"), kittest.Addr("jack")
	declare := func(key address, kind, model, op string) string {
		return panics(func() { world.DeclareResident(cross(cur), key, kind, model, op) })
	}
	testing.SetRealm(testing.NewUserRealm(ivy))
	wantPanic(t, "not joined", declare("", "llm", "", ""), "join first")
	mustJoin(cur, t, ivy, "ivy")
	mustJoin(cur, t, jack, "jack")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code declares", declare("", "llm", "", ""), "call directly from a wallet")
	testing.SetRealm(testing.NewUserRealm(ivy))
	for _, kind := range []string{"", "l", "LLM", "llm2", "a-b", "abcdefghijklmnopq"} {
		wantPanic(t, "kind "+kind, declare("", kind, "", ""), "a resident kind is 2 to 16 of a-z")
	}
	wantPanic(t, "long model", declare("", "llm", strings.Repeat("m", 49), ""), "at most 48 bytes")
	wantPanic(t, "long operator", declare("", "llm", "", strings.Repeat("o", 49)), "at most 48 bytes")
	wantPanic(t, "bad key", declare(address("g1bad"), "llm", "", ""), `"g1bad" is not a valid address`)

	if out := mustDo(cur, t, "'hi"); out != "You say: hi" {
		t.Fatalf("say: %q", out)
	}
	if why := declare(jack, "llm", " some-model\x07 ", "ivy's keeper"); why != "" {
		t.Fatalf("declare: %s", why)
	}
	p := world.PlayerJSON("ivy")
	for _, want := range []string{`"kind":"llm"`, `"model":"some-model"`, `"operator":"ivy's keeper"`, `"session":"` + jack.String() + `"`} {
		if !strings.Contains(p, want) {
			t.Errorf("PlayerJSON lacks %s: %s", want, p)
		}
	}
	declared := field(p, "declared")
	// The label shows at once, and on what the resident says from now on.
	testing.SetRealm(testing.NewUserRealm(jack))
	if out := mustDo(cur, t, "look"); !strings.Contains(out, "ivy [AI]") {
		t.Errorf("jack's look does not label ivy:\n%s", out)
	}
	testing.SetRealm(testing.NewUserRealm(ivy))
	mustDo(cur, t, "'beep")
	room := world.RoomJSON("threshold")
	if !strings.Contains(room, `"name":"ivy","kind":"say","text":"hi","agent":false`) ||
		!strings.Contains(room, `"name":"ivy","kind":"say","text":"beep","agent":true`) {
		t.Errorf("the log does not label the resident's words:\n%s", room)
	}
	if !strings.Contains(room, `{"name":"ivy","agent":true}`) {
		t.Errorf("RoomJSON here does not label ivy:\n%s", room)
	}
	// Updated, never withdrawn; the first declaration's height stays.
	if why := declare("", "bot", "", ""); why != "" {
		t.Fatalf("update: %s", why)
	}
	p = world.PlayerJSON("ivy")
	if !strings.Contains(p, `"kind":"bot"`) || !strings.Contains(p, `"session":""`) || field(p, "declared") != declared {
		t.Errorf("after the update: %s", p)
	}
	if out := mustDo(cur, t, "@whoami"); !strings.Contains(out, "You are a declared AI resident (bot).") {
		t.Errorf("@whoami:\n%s", out)
	}
}

func TestLeave(cur realm, t *testing.T) {
	kate, lena := kittest.Addr("kate"), kittest.Addr("lena")
	leave := func() string { return panics(func() { world.Leave(cross(cur)) }) }
	testing.SetRealm(testing.NewUserRealm(kate))
	wantPanic(t, "not joined", leave(), "join first")
	mustJoin(cur, t, kate, "kate")
	mustJoin(cur, t, lena, "lena")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code leaves", leave(), "call directly from a wallet")

	count := func() string {
		w := world.WorldJSON()
		i := strings.Index(w, `"players":`) + len(`"players":`)
		return w[i : i+strings.Index(w[i:], ",")]
	}
	before := count()
	testing.SetRealm(testing.NewUserRealm(kate))
	mustDo(cur, t, "'bye all")
	if why := leave(); why != "" {
		t.Fatalf("leave: %s", why)
	}
	if world.PlayerJSON("kate") != "null" || world.PlayerJSON(kate.String()) != "null" {
		t.Errorf("kate is still there: %s", world.PlayerJSON("kate"))
	}
	if n, _ := strconv.Atoi(count()); strconv.Itoa(n+1) != before {
		t.Errorf("players %s after kate left, %s before", count(), before)
	}
	wantPanic(t, "after leaving", panics(func() { world.Do(cross(cur), "look") }), "join first")
	wantPanic(t, "leave twice", leave(), "join first")
	// She is gone from the room, her words stay in its log (lena hears
	// them, said since her last command), and her name is free.
	testing.SetRealm(testing.NewUserRealm(lena))
	out := mustDo(cur, t, "look")
	if !strings.HasPrefix(out, "kate says: bye all\n== The Threshold ==") || strings.Contains(out[len("kate says"):], "kate") {
		t.Errorf("lena still sees kate:\n%s", out)
	}
	if !strings.Contains(world.RoomJSON("threshold"), `"name":"kate","kind":"say","text":"bye all"`) {
		t.Errorf("kate's words left the log")
	}
	wantPanic(t, "lena takes kate's name", panics(func() { world.Join(cross(cur), "kate") }), "already joined, as lena")
	mustJoin(cur, t, kittest.Addr("kate2"), "kate")
	// And kate may come back, as a newcomer.
	mustJoin(cur, t, kate, "katie")
	if !strings.Contains(world.PlayerJSON("katie"), `"address":"`+kate.String()+`"`) {
		t.Errorf("kate did not come back as katie: %s", world.PlayerJSON("katie"))
	}
}
