package world

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/grammar/v1"
	"gno.land/p/nym-warren001/kit/v1"
)

// The typed reads (reads.gno): Solved, Holds, NameOf and SolvesOf. A room
// solves and grants through the world's own turn, as any room does, and
// its handler asks the reads while its code runs. Then they are asked
// with hostile arguments: none may answer yes for anything but the exact
// account, room path or slug, and issuer.
func TestTypedReads(cur realm, t *testing.T) {
	const gate = "gno.land/r/test/typedgate/v1"
	slug := "typedgate" + strings.Repeat("x", MaxSlug-len("typedgate")) // as long as a slug can be
	a := address("g1typedxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxab")
	if Solved(a, "threshold") || Holds(a, gate, "") || NameOf(a) != "" || SolvesOf(a) != 0 {
		t.Fatalf("a stranger has something")
	}

	// The room grants a lens and solves the first time, and asks the
	// reads first, under the world's lock: the second pull finds both.
	asked := ""
	r := &room{path: gate, slug: slug, title: "Typed Gate", listed: true, verbs: []string{"pull"}}
	r.handle = func(cur realm, ctx kit.Ctx) kit.Reply {
		if Solved(ctx.Actor, gate) && Holds(ctx.Actor, gate, "lens") {
			asked = NameOf(ctx.Actor)
			return kit.Say("Nothing more.")
		}
		return kit.Say("Click.").Give("lens", "brass lens", "").Solve()
	}
	rooms.Set(gate, r)
	slugs.Set(r.slug, gate)
	p := &player{addr: a, name: "typed", at: r}
	addPlayer(p)
	alive := counts.alive
	defer func() {
		// The package's tests share one world: leave it as it was.
		if wd.playerOf(a) != nil {
			removePlayer(wd.playerOf(a))
		}
		rooms.Remove(gate)
		slugs.Remove(r.slug)
		counts.alive = alive
	}()
	p.cur = p.addProg(gate)
	p.setProg(p.cur, 1, 0)
	p.addProg(self) // a room it has been in and not solved
	if Solved(a, gate) || Solved(a, slug) || Holds(a, gate, "lens") || NameOf(a) != "typed" {
		t.Errorf("before the solve: solved %v, holds %v, name %q", Solved(a, gate), Holds(a, gate, "lens"), NameOf(a))
	}
	pull := func() string {
		tn := &turn{p: p, r: r, cmd: grammar.Parse("pull lever")}
		tn.dispatch(cur)
		return strings.Join(tn.out, "\n")
	}
	if got := pull(); got != "Click." {
		t.Fatalf("first pull: %q", got)
	}
	if !Solved(a, gate) || !Solved(a, slug) || SolvesOf(a) != 1 || !Holds(a, gate, "lens") || !Holds(a, gate, "") {
		t.Errorf("after the solve: by path %v, by slug %v, solves %d, holds %v", Solved(a, gate), Solved(a, slug), SolvesOf(a), Holds(a, gate, "lens"))
	}
	if got := pull(); got != "Nothing more." || asked != "typed" {
		t.Errorf("second pull: %q, the handler read the name %q", got, asked)
	}
	// The same answers as PlayerJSON's progress, which a successor reads.
	js := PlayerJSON(string(a))
	if !strings.Contains(js, `{"room":"`+gate+`","visits":1,"solved":true`) ||
		!strings.Contains(js, `{"room":"`+self+`","visits":0,"solved":false`) || Solved(a, self) || Solved(a, "threshold") {
		t.Errorf("Solved and PlayerJSON disagree: %s", js)
	}

	// Hostile rooms: a prefix, a longer path, the stored record itself
	// (the path and its five bytes of counts), the slug cut short or one
	// byte too long, another case, empty, huge.
	record := p.prog[p.progIndex(gate)]
	for _, room := range []string{"", gate[:len(gate)-1], gate + "/", gate + "\x00", record, record[:len(record)-1],
		slug[:len(slug)-1], slug + "x", strings.ToUpper(gate), strings.ToUpper(slug), "nowhere", strings.Repeat("x", 100000)} {
		if Solved(a, room) {
			if len(room) > 60 {
				room = room[:60] + "..."
			}
			t.Errorf("Solved(%q) is true", room)
		}
	}
	// Hostile accounts: another case, cut short, padded, empty.
	for _, who := range []address{"", a[:len(a)-1], a + " ", address(strings.ToUpper(string(a))), "g1" + a[2:len(a)-2] + "zz"} {
		if Solved(who, gate) || Holds(who, gate, "") || NameOf(who) != "" || SolvesOf(who) != 0 {
			t.Errorf("%q passes for %s", who, a)
		}
	}
	// Hostile issuers and kinds: an empty issuer matches nothing, whatever
	// the kind; a look-alike's realm, a prefix or another case is not the
	// issuer; the item's name is not its kind.
	for _, c := range [][2]string{{"", "lens"}, {"", ""}, {"gno.land/r/test/forger/v1", "lens"}, {gate[:len(gate)-3], "lens"},
		{gate + "/", ""}, {strings.ToUpper(gate), "lens"}, {slug, "lens"}, {gate, "Lens"}, {gate, "lens "}, {gate, "brass lens"}} {
		if Holds(a, c[0], c[1]) {
			t.Errorf("Holds(%q, %q) is true", c[0], c[1])
		}
	}

	// Gone: an item given away is not held; an account that leaves is a
	// stranger again, and one that joins again has solved nothing.
	lens := p.inv[0]
	p.inv = nil
	if Holds(a, gate, "") || !Solved(a, gate) {
		t.Errorf("after giving the lens away: holds %v, solved %v", Holds(a, gate, ""), Solved(a, gate))
	}
	p.inv = []item{lens}
	removePlayer(p)
	if Solved(a, gate) || Holds(a, gate, "") || NameOf(a) != "" || SolvesOf(a) != 0 {
		t.Errorf("an account that left still has something")
	}
	again := &player{addr: a, name: "again"}
	addPlayer(again)
	if Solved(a, gate) || NameOf(a) != "again" || SolvesOf(a) != 0 {
		t.Errorf("an account that joined again: solved %v, name %q", Solved(a, gate), NameOf(a))
	}
	removePlayer(again)
}
