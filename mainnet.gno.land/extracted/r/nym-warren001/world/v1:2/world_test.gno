package world_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

const self = "gno.land/r/nym-warren001/world/v1"

// Tests of the entry points' refusals and the reads, from outside the
// package (a call from inside it would come from the world itself). The fixtures' transcripts (fixtures/*/v1) play the same entry
// points end to end against real rooms.

const (
	tOwner = address("g1h32vs2xsguxu3pr7cayzdsgpwjhuxnhlvh882s")
)

var (
	tAlice = kittest.Addr("alice")
	tBob   = kittest.Addr("bob")
	tCarol = kittest.Addr("carol")
)

// panics runs f and returns its panic message, or "".
func panics(f func()) string {
	r := revive(f)
	if r == nil {
		return ""
	}
	if s, ok := r.(string); ok {
		return s
	}
	return "panic"
}

func wantPanic(t *testing.T, what, got, want string) {
	t.Helper()
	if !strings.Contains(got, want) {
		t.Errorf("%s: panic %q, want %q", what, got, want)
	}
}

// register registers the realm at path as a room, in a transaction its
// owner signs, as a deployment would be.
func register(cur realm, path string, spec kit.Spec) string {
	if spec.Owner != "" {
		testing.SetOriginCaller(spec.Owner)
	}
	testing.SetRealm(testing.NewCodeRealm(path))
	return panics(func() { world.RegisterRoom(cross(cur), spec, nil, nil) })
}

// field returns the string value of the first "key":"..." in a JSON text,
// or "" (enough for the flat values these tests read).
func field(js, key string) string {
	at := `"` + key + `":"`
	i := strings.Index(js, at)
	if i < 0 {
		return ""
	}
	rest := js[i+len(at):]
	return rest[:strings.Index(rest, `"`)]
}

// mustDo runs a command for the current realm's user and fails the test on
// a panic.
func mustDo(cur realm, t *testing.T, cmd string) string {
	t.Helper()
	out := ""
	if why := panics(func() { out = world.Do(cross(cur), cmd) }); why != "" {
		t.Fatalf("%s: %s", cmd, why)
	}
	return out
}

func mustJoin(cur realm, t *testing.T, addr address, name string) {
	t.Helper()
	testing.SetRealm(testing.NewUserRealm(addr))
	if why := panics(func() { world.Join(cross(cur), name) }); why != "" {
		t.Fatalf("join %s: %s", name, why)
	}
}

func TestJoin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(tAlice))
	wantPanic(t, "do before join", panics(func() { world.Do(cross(cur), "look") }), "warren: join first")
	wantPanic(t, "bad name", panics(func() { world.Join(cross(cur), "A") }), "a name is 3 to 16")
	wantPanic(t, "reserved", panics(func() { world.Join(cross(cur), "admin") }), "reserved")
	out := ""
	if why := panics(func() { out = world.Join(cross(cur), "  Alice ") }); why != "" {
		t.Fatalf("join: %s", why)
	}
	if !strings.HasPrefix(out, "Welcome to the Warren, alice!\n== The Threshold ==\n") {
		t.Errorf("join output:\n%s", out)
	}
	wantPanic(t, "join twice", panics(func() { world.Join(cross(cur), "other") }), "already joined, as alice")
	testing.SetRealm(testing.NewUserRealm(tBob))
	wantPanic(t, "name taken", panics(func() { world.Join(cross(cur), "alice") }), "the name alice is taken")

	// Code may not play: entry points are for wallets.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/bot"))
	wantPanic(t, "code calls Do", panics(func() { world.Do(cross(cur), "look") }), "call directly from a wallet")
	wantPanic(t, "code calls Join", panics(func() { world.Join(cross(cur), "botty") }), "call directly from a wallet")
}

func TestRegisterRoom(cur realm, t *testing.T) {
	good := kit.Spec{Owner: tOwner, Title: "Test Room", Blurb: "A room.\nTwo lines.", Verbs: "pull, push,pull"}
	testing.SetRealm(testing.NewUserRealm(tAlice))
	wantPanic(t, "user", panics(func() { world.RegisterRoom(cross(cur), good, nil, nil) }), "registered by a deployed realm")
	wantPanic(t, "world", register(cur, self, good), "the world is not a room")
	wantPanic(t, "no owner", register(cur, "gno.land/r/test/a", kit.Spec{Title: "A"}), "owner is not a valid address")
	shouted := address(strings.ToUpper(tOwner.String()))
	wantPanic(t, "upper-case owner", register(cur, "gno.land/r/test/a", kit.Spec{Owner: shouted, Title: "A"}), "owner is not a valid address")
	// A room cannot name as its owner anyone but the account that signs
	// its registration.
	testing.SetOriginCaller(tAlice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/a"))
	wantPanic(t, "framed owner", panics(func() { world.RegisterRoom(cross(cur), kit.Spec{Owner: tCarol, Title: "A"}, nil, nil) }),
		"a room's owner must be the account that signs its registration")
	wantPanic(t, "invisible title", register(cur, "gno.land/r/test/a", kit.Spec{Owner: tOwner, Title: "\u200b\u3000"}), "a title with a letter or digit")
	wantPanic(t, "long blurb", register(cur, "gno.land/r/test/a", kit.Spec{Owner: tOwner, Title: "A", Blurb: strings.Repeat("b", 601)}), "blurb longer than 600 bytes")
	wantPanic(t, "bad scene", register(cur, "gno.land/r/test/a", kit.Spec{Owner: tOwner, Title: "A", Scene: "bg=nowhere"}), "bad scene")
	wantPanic(t, "bad verb", register(cur, "gno.land/r/test/a", kit.Spec{Owner: tOwner, Title: "A", Verbs: "pull,Push"}), `bad verb "Push"`)
	wantPanic(t, "many verbs", register(cur, "gno.land/r/test/a", kit.Spec{Owner: tOwner, Title: "A", Verbs: "a,b,c,d,e,f,g,h,i,j,k,l,m,n,o,p,q"}), "more than 16 verbs")

	if why := register(cur, "gno.land/r/test/tested/v1", good); why != "" {
		t.Fatalf("register: %s", why)
	}
	wantPanic(t, "twice", register(cur, "gno.land/r/test/tested/v1", good), "already registered")
	room := world.RoomJSON("tested")
	for _, want := range []string{`"title":"Test Room"`, `"blurb":"A room. Two lines."`, `"verbs":["pull","push"]`, `"listed":true`, `"placed":false`, `"owner":"` + tOwner.String() + `"`} {
		if !strings.Contains(room, want) {
			t.Errorf("registered room lacks %s:\n%s", want, room)
		}
	}
	// A second room whose path ends the same way gets the next slug.
	if why := register(cur, "gno.land/r/other/tested/v1", good); why != "" {
		t.Fatalf("register: %s", why)
	}
	if !strings.Contains(world.RoomJSON("gno.land/r/other/tested/v1"), `"slug":"tested-2"`) {
		t.Errorf("second slug: %s", world.RoomJSON("gno.land/r/other/tested/v1"))
	}

	// UpdateRoom: only by the room itself, and the owner stays.
	testing.SetRealm(testing.NewUserRealm(tAlice))
	wantPanic(t, "update by user", panics(func() { world.UpdateRoom(cross(cur), kit.Spec{Title: "B"}) }), "only a registered room")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/unknown"))
	wantPanic(t, "update by stranger", panics(func() { world.UpdateRoom(cross(cur), kit.Spec{Title: "B"}) }), "only a registered room")
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/test/tested/v1"))
	if why := panics(func() {
		world.UpdateRoom(cross(cur), kit.Spec{Owner: tAlice, Title: "Renamed", Scene: "bg=cave;floor=sand"})
	}); why != "" {
		t.Fatalf("update: %s", why)
	}
	room = world.RoomJSON("tested")
	if !strings.Contains(room, `"title":"Renamed"`) || !strings.Contains(room, `"owner":"`+tOwner.String()+`"`) || !strings.Contains(room, `"scene":"bg=cave;floor=sand"`) {
		t.Errorf("updated room: %s", room)
	}
}

func TestDig(cur realm, t *testing.T) {
	spec := kit.Spec{Owner: tCarol, Title: "Carol's Den"}
	if why := register(cur, "gno.land/r/test/den", spec); why != "" {
		t.Fatalf("register: %s", why)
	}
	spec.Title = "Carol's Loft"
	if why := register(cur, "gno.land/r/test/loft", spec); why != "" {
		t.Fatalf("register: %s", why)
	}
	testing.SetRealm(testing.NewUserRealm(tCarol))
	world.Join(cross(cur), "carol")
	// Carol owns den and loft; the Threshold is open, so she may dig from
	// it into her own room.
	dig := func(from, dir, to, back string) string {
		return panics(func() { world.Dig(cross(cur), from, dir, to, back) })
	}
	wantPanic(t, "bad dir", dig("den", "Up Stairs", "loft", ""), "bad exit name")
	wantPanic(t, "self", dig("den", "up", "den", ""), "cannot lead into the room it leaves")
	wantPanic(t, "unknown", dig("den", "up", "nowhere", ""), `no room "nowhere"`)
	if why := dig("threshold", "S", "den", "n"); why != "" {
		t.Fatalf("dig from the open threshold: %s", why)
	}
	wantPanic(t, "taken", dig("threshold", "south", "loft", ""), "already has an exit south")
	wantPanic(t, "one each", dig("threshold", "east", "loft", ""), "you already have an exit from threshold; an open room gives each builder one")
	if why := dig("den", "up", "loft", "down"); why != "" {
		t.Fatalf("dig den up: %s", why)
	}
	den, loft := world.RoomJSON("den"), world.RoomJSON("loft")
	if !strings.Contains(den, `"x":0,"y":1,"placed":true`) || !strings.Contains(den, `"exits":[{"dir":"north"`) {
		t.Errorf("den: %s", den)
	}
	if !strings.Contains(loft, `"placed":true`) || !strings.Contains(loft, `{"dir":"down","to":"gno.land/r/test/den","slug":"den"}`) {
		t.Errorf("loft: %s", loft)
	}
	// Others may not dig from or back from carol's rooms.
	testing.SetRealm(testing.NewUserRealm(tBob))
	world.Join(cross(cur), "bob")
	wantPanic(t, "stranger", dig("den", "east", "loft", ""), "you can only dig from a room you own")
	wantPanic(t, "stranger undig", panics(func() { world.Undig(cross(cur), "den", "up") }), "you can only undig")
	// Twelve exits at most.
	testing.SetRealm(testing.NewUserRealm(tCarol))
	for i := 0; i < world.MaxExits-2; i++ {
		if why := dig("den", "door"+string(rune('a'+i)), "loft", ""); why != "" {
			t.Fatalf("dig %d: %s", i, why)
		}
	}
	wantPanic(t, "full", dig("den", "doorz", "loft", ""), "already has 12 exits")

	// Walk: carol goes south into the den, then up.
	out := world.Do(cross(cur), "s")
	if !strings.Contains(out, "== Carol's Den ==") || !strings.Contains(out, "Exits: north, up, ") {
		t.Errorf("s:\n%s", out)
	}
	out = world.Do(cross(cur), "go up")
	if !strings.Contains(out, "== Carol's Loft ==") {
		t.Errorf("go up:\n%s", out)
	}
	if out = world.Do(cross(cur), "w"); out != "You can't go that way." {
		t.Errorf("w: %q", out)
	}
	// Undig the way back down: the loft has no exits left.
	if why := panics(func() { world.Undig(cross(cur), "loft", "down") }); why != "" {
		t.Fatalf("undig: %s", why)
	}
	wantPanic(t, "undig twice", panics(func() { world.Undig(cross(cur), "loft", "down") }), "has no exit down")
	if out = world.Do(cross(cur), "look"); !strings.Contains(out, "Exits: none") {
		t.Errorf("look:\n%s", out)
	}
	if out = world.Do(cross(cur), "home"); !strings.Contains(out, "== The Threshold ==") {
		t.Errorf("home:\n%s", out)
	}
}

func TestReads(cur realm, t *testing.T) {
	if got := world.RoomJSON("nowhere"); got != "null" {
		t.Errorf("world.RoomJSON(nowhere) = %s", got)
	}
	if got := world.PlayerJSON("nobody"); got != "null" {
		t.Errorf("world.PlayerJSON(nobody) = %s", got)
	}
	room := world.RoomJSON("threshold")
	for _, want := range []string{
		`"path":"` + self + `"`, `"slug":"threshold"`, `"title":"The Threshold"`, `"scene":"bg=stone;floor=stone;`,
		`"x":0`, `"y":0`, `"placed":true`, `"listed":true`, `"open":true`, `"jar":"g1`, `"log":[`, `"here":[`, `"floor":[]`,
	} {
		if !strings.Contains(room, want) {
			t.Errorf("world.RoomJSON(threshold) lacks %s:\n%s", want, room)
		}
	}
	if world.RoomJSON(self) != room {
		t.Errorf("RoomJSON by path and by slug differ")
	}
	if got := world.WorldJSON(); !strings.Contains(got, `"spawn":"`+self+`"`) || !strings.Contains(got, `"rooms":`) {
		t.Errorf("WorldJSON = %s", got)
	}
	if got := world.RoomsJSON(1); !strings.HasPrefix(got, `[{"slug":"threshold"`) || got != world.RoomsJSON(-3) {
		t.Errorf("RoomsJSON = %s", got)
	}
	if got := world.RoomsJSON(2); got != "[]" {
		t.Errorf("RoomsJSON past the end = %s", got)
	}
	if !strings.HasPrefix(world.SceneSVG("threshold"), "<svg") || world.SceneSVG("nowhere") != "" {
		t.Errorf("SceneSVG")
	}
	if !strings.HasPrefix(world.MapSVG(), "<svg") {
		t.Errorf("MapSVG")
	}
	if world.RoomOwner("nowhere") != "" || !strings.Contains(world.WorldJSON(), `"admin":"`+world.RoomOwner("threshold").String()+`"`) {
		t.Errorf("RoomOwner")
	}
	testing.SetRealm(testing.NewUserRealm(tCarol))
	if world.PlayerJSON("carol") == "null" {
		world.Join(cross(cur), "carol")
	}
	world.Do(cross(cur), "'quote \" and \\ and \x01")
	if room := world.RoomJSON("threshold"); !strings.Contains(room, `"kind":"say","text":"quote \" and \\ and"`) {
		t.Errorf("say is not in the log, escaped:\n%s", room)
	}
	p := world.PlayerJSON("carol")
	if p != world.PlayerJSON(tCarol.String()) || !strings.Contains(p, `"name":"carol"`) || !strings.Contains(p, `"address":"`+tCarol.String()+`"`) {
		t.Errorf("PlayerJSON = %s", p)
	}
}

// TestHearing: a command shows first what the others in the room said and
// did since the player's last command, and a player who walks into a room
// hears its last lines after its look, marked as earlier. Nothing is heard
// twice.
func TestHearing(cur realm, t *testing.T) {
	host, amy, bo := kittest.Addr("host"), kittest.Addr("amy"), kittest.Addr("bo")
	if why := register(cur, "gno.land/r/test/parlor", kit.Spec{Owner: host, Title: "Parlor"}); why != "" {
		t.Fatalf("register: %s", why)
	}
	testing.SetRealm(testing.NewUserRealm(host))
	if why := panics(func() { world.Dig(cross(cur), "threshold", "parlor", "parlor", "out") }); why != "" {
		t.Fatalf("dig: %s", why)
	}
	mustJoin(cur, t, amy, "amy")
	if out := mustDo(cur, t, "go parlor"); !strings.HasPrefix(out, "== Parlor ==") || strings.Contains(out, "says") {
		t.Errorf("amy walks in:\n%s", out)
	}
	if out := mustDo(cur, t, "'hi there"); out != "You say: hi there" {
		t.Errorf("say: %q", out)
	}
	if out := mustDo(cur, t, ":waves"); out != "amy waves." {
		t.Errorf("emote: %q", out)
	}
	mustJoin(cur, t, bo, "bob2")
	if out := mustDo(cur, t, "go parlor"); !strings.HasPrefix(out, "== Parlor ==") || !strings.HasSuffix(out, "\nEarlier here:\namy says: hi there\namy waves.") {
		t.Errorf("bo walks in and hears the room:\n%s", out)
	}
	if out := mustDo(cur, t, "look"); !strings.HasPrefix(out, "== Parlor ==") || strings.Contains(out, "says") {
		t.Errorf("bo hears it twice:\n%s", out)
	}
	if out := mustDo(cur, t, "'hello amy"); out != "You say: hello amy" {
		t.Errorf("bo says: %q", out)
	}
	testing.SetRealm(testing.NewUserRealm(amy))
	if out := mustDo(cur, t, "look around"); !strings.HasPrefix(out, "bob2 says: hello amy\n== Parlor ==") || strings.Contains(out, "amy says") {
		t.Errorf("amy hears bo:\n%s", out)
	}
	if out := mustDo(cur, t, "look around"); !strings.HasPrefix(out, "== Parlor ==") {
		t.Errorf("amy hears bo twice:\n%s", out)
	}
	// A verb nobody here understands, in a room without code.
	if out := mustDo(cur, t, "dance"); out != `"dance" is not a command here. Type help to see what you can do.` {
		t.Errorf("dance: %q", out)
	}
	// A slip of the keys gets the nearest word this room understands.
	for _, c := range []struct{ in, want string }{
		{"lok", `"lok" is not a command here. Did you mean look?`},
		{"invetory", `"invetory" is not a command here. Did you mean inventory?`},
		{"hlep me", `"hlep" is not a command here. Did you mean help?`},
		{"xyzzy", `"xyzzy" is not a command here. Type help to see what you can do.`},
		{"@exts", "Unknown command @exts. Did you mean @exits?"},
		{"@sorce", "Unknown command @sorce. Did you mean @source?"},
		{"@sauce", "Unknown command @sauce. Try help."}, // two edits out
		{"@frob", "Unknown command @frob. Try help."},
	} {
		if out := mustDo(cur, t, c.in); out != c.want {
			t.Errorf("%s: %q", c.in, out)
		}
	}
	if out := mustDo(cur, t, "help"); strings.Count(out, "\n") != 4 || !strings.HasPrefix(out, "Move: ") || !strings.Contains(out, "\nWorld: @exits") {
		t.Errorf("help:\n%s", out)
	}
	if out := mustDo(cur, t, "who"); !strings.Contains(out, "Here: you, bob2.") || !strings.HasSuffix(out, " players in the Warren.") {
		t.Errorf("who:\n%s", out)
	}
}

// TestJourneyLift: home is not walked, so the trail marks it with an
// empty step, PlayerJSON lists where (lifts), and the journey neither
// draws a line there nor writes an arrow.
func TestJourneyLift(cur realm, t *testing.T) {
	hanger, wanda := kittest.Addr("hanger"), kittest.Addr("wanda")
	if why := register(cur, "gno.land/r/test/gallery", kit.Spec{Owner: hanger, Title: "Gallery"}); why != "" {
		t.Fatalf("register: %s", why)
	}
	testing.SetRealm(testing.NewUserRealm(hanger))
	if why := panics(func() { world.Dig(cross(cur), "threshold", "gallery", "gallery", "back") }); why != "" {
		t.Fatalf("dig: %s", why)
	}
	mustJoin(cur, t, wanda, "wanda")
	for _, c := range []string{"go gallery", "go back", "go gallery", "home", "home"} {
		mustDo(cur, t, c)
	}
	p := world.PlayerJSON("wanda")
	if i := strings.Index(p, `"trail"`); i < 0 || !strings.HasPrefix(p[i:], `"trail":["threshold","gallery","threshold","gallery","threshold"],"lifts":[4]`) {
		t.Errorf("PlayerJSON: %s", p)
	}
	j := world.Render("journey/wanda")
	if !strings.Contains(j, "The last 5 steps: ") || strings.Count(j, ") → [") != 3 || !strings.Contains(j, "ghost/gallery), then [The Threshold](") ||
		strings.Count(j, "M140%20140") != 4 { // the path, drawn twice (glow and line), lifts back to the Threshold
		t.Errorf("journey page:\n%s", j)
	}
}

// TestExitsStayAligned: nine builders each dig a way from an open hub to a
// room of their own, and the hub's keeper undigs two from the middle. The
// exits keep the order they were dug in and lead where they were dug to,
// and each way stays its builder's (one each from an open room): the
// hub's three exit slices (exits, to, diggers) stay aligned through
// Dig and Undig.
func TestExitsStayAligned(cur realm, t *testing.T) {
	keeper := kittest.Addr("hubkeeper")
	if why := register(cur, "gno.land/r/test/hub", kit.Spec{Owner: keeper, Title: "Hub"}); why != "" {
		t.Fatalf("register hub: %s", why)
	}
	spokes := "abcdefghi"
	for i := 0; i < len(spokes); i++ {
		s := "spoke" + spokes[i:i+1]
		if why := register(cur, "gno.land/r/test/"+s, kit.Spec{Owner: kittest.Addr("b" + s), Title: s}); why != "" {
			t.Fatalf("register %s: %s", s, why)
		}
	}
	testing.SetRealm(testing.NewUserRealm(keeper))
	if why := panics(func() { world.SetOpen(cross(cur), "hub", true) }); why != "" {
		t.Fatalf("open: %s", why)
	}
	dig := func(exit string, c byte) string {
		return panics(func() { world.Dig(cross(cur), "hub", exit, "spoke"+string(c), "") })
	}
	check := func(when, want string) {
		exits := ""
		for _, e := range strings.Split(world.RoomJSON("hub"), `{"dir":"e`)[1:] {
			c := e[:1]
			if !strings.HasPrefix(e, c+`","to":"gno.land/r/test/spoke`+c+`","slug":"spoke`+c+`"}`) {
				t.Errorf("%s: exit e%s: %s", when, c, e[:80])
			}
			exits += c
		}
		if exits != want {
			t.Errorf("%s: exits %q, want %q", when, exits, want)
		}
	}
	for i := 0; i < len(spokes); i++ {
		testing.SetRealm(testing.NewUserRealm(kittest.Addr("bspoke" + spokes[i:i+1])))
		if why := dig("e"+spokes[i:i+1], spokes[i]); why != "" {
			t.Fatalf("dig e%c: %s", spokes[i], why)
		}
	}
	check("dug nine", "abcdefghi")
	testing.SetRealm(testing.NewUserRealm(keeper))
	for _, e := range []string{"ee", "ea"} {
		if why := panics(func() { world.Undig(cross(cur), "hub", e) }); why != "" {
			t.Fatalf("undig %s: %s", e, why)
		}
	}
	check("undug two", "bcdfghi")
	// Builder f still has its way out; e has none now, so may dig again.
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("bspokef")))
	wantPanic(t, "f again", dig("fz", 'f'), "you already have an exit from hub")
	testing.SetRealm(testing.NewUserRealm(kittest.Addr("bspokee")))
	if why := dig("ee", 'e'); why != "" {
		t.Fatalf("e again: %s", why)
	}
	check("dug again", "bcdfghie")
}
