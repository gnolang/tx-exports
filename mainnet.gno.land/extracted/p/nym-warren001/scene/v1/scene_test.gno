package scene

import (
	"strconv"
	"strings"
	"testing"
)

// svgHead is how every SVG starts.
const svgHead = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 192 128" width="576" height="384" shape-rendering="crispEdges"><defs>`

// ---------------------------------------------------------------------------
// Validate

// Every rule Validate enforces, with the reason it gives. (The generated
// parity test holds many more specs, checked against scene.ts.)
var rejections = []struct{ rule, spec, want string }{
	{"empty clause", "bg=stone;;floor=wood", "clause 2: empty clause"},
	{"trailing separator", "bg=stone;", "clause 2: empty clause"},
	{"no key=value", "chest@3,3", "clause 1: want key=value"},
	{"unknown key", "wall=stone", `clause 1: unknown key "wall" (want bg, floor, prop or light)`},
	{"unknown wall", "bg=lava", `clause 1: unknown wall "lava" (want stone, brick, wood, cave, hedge, stars)`},
	{"unknown floor", "floor=lava", `clause 1: unknown floor "lava" (want wood, stone, moss, tile, carpet, sand)`},
	{"floor as wall", "bg=carpet", `clause 1: unknown wall "carpet" (want stone, brick, wood, cave, hedge, stars)`},
	{"bg twice", "bg=stone;floor=wood;bg=stone", "clause 3: bg is set twice"},
	{"floor twice", "floor=wood;floor=sand", "clause 2: floor is set twice"},
	{"space", "bg=stone; floor=wood", "clause 2: spaces are not allowed"},
	{"uppercase key", "Prop=chest@3,3", `clause 1: unexpected "P"`},
	{"uppercase sprite", "prop=Chest@3,3", `clause 1: unexpected "C"`},
	{"uppercase name", "prop=Box:chest@3,3", `clause 1: unexpected "B"`},
	{"punctuation", "prop=ch!est@3,3", `clause 1: unexpected "!"`},
	{"tilde", "bg=st~ne", `clause 1: unexpected "~"`},
	{"control character", "bg=stone\t", "clause 1: unexpected character"},
	{"NUL", "bg=\x00", "clause 1: unexpected character"},
	{"non-ASCII", "prop=chest@3,3;bg=pierré", "clause 2: unexpected character"},
	{"invalid UTF-8", "bg=\xff\xfe", "clause 1: unexpected character"},
	{"second =", "bg=stone=brick", `clause 1: unexpected "="`},
	{"second :", "prop=a:b:chest@3,3", `clause 1: unexpected ":"`},
	{"second @", "prop=chest@3,3@4,4", `clause 1: unexpected "@"`},
	{"no position", "prop=chest", "clause 1: want prop=[name:]sprite[.state]@x,y"},
	{"name after position", "light=candle@3,3:a", "clause 1: want light=[name:]sprite[.state]@x,y"},
	{"empty name", "prop=:chest@3,3", `clause 1: bad name "" (want a letter, then up to 11 letters or digits)`},
	{"name starts with a digit", "prop=9lives:chest@3,3", `clause 1: bad name "9lives" (want a letter, then up to 11 letters or digits)`},
	{"name too long", "prop=abcdefghijklm:chest@3,3", `clause 1: bad name "abcdefghijklm" (want a letter, then up to 11 letters or digits)`},
	{"dot in name", "prop=a.b:chest@3,3", `clause 1: bad name "a.b" (want a letter, then up to 11 letters or digits)`},
	{"unknown sprite", "prop=dragon@3,3", `clause 1: unknown sprite "dragon"`},
	{"wall as prop", "prop=brick@3,3", `clause 1: unknown sprite "brick"`},
	{"fixture as prop", "prop=avatar@3,3", `clause 1: unknown sprite "avatar"`},
	{"trapdoor as prop", "prop=trapdoor.open@3,3", `clause 1: unknown sprite "trapdoor"`},
	{"empty sprite", "prop=@3,3", `clause 1: unknown sprite ""`},
	{"bad state", "prop=chest.ajar@3,3", `clause 1: chest has no state "ajar" (want closed, open)`},
	{"empty state", "prop=lever.@3,3", `clause 1: lever has no state "" (want up, down)`},
	{"state of a stateless sprite", "prop=table.open@3,3", "clause 1: table has no states"},
	{"light as prop", "prop=torch@3,3", "clause 1: torch is a light (write light=torch@x,y)"},
	{"prop as light", "light=chest@3,3", "clause 1: chest is not a light (write prop=chest@x,y)"},
	{"x off the grid", "prop=chest@12,3", `clause 1: cell "12,3" is off the 12x8 grid`},
	{"y off the grid", "prop=chest@3,8", `clause 1: cell "3,8" is off the 12x8 grid`},
	{"negative", "prop=chest@-1,3", `clause 1: unexpected "-"`},
	{"leading zero", "prop=chest@03,3", `clause 1: cell "03,3" is off the 12x8 grid`},
	{"one coordinate", "prop=chest@3", `clause 1: cell "3" is off the 12x8 grid`},
	{"three coordinates", "prop=chest@3,3,3", `clause 1: cell "3,3,3" is off the 12x8 grid`},
	{"letters for a cell", "prop=chest@x,y", `clause 1: cell "x,y" is off the 12x8 grid`},
	{"huge cell", "prop=chest@99999999999999999999999999,1", `clause 1: cell "999999999999999999999999..." is off the 12x8 grid`},
	{"exit cell", "prop=chest@5,0", "clause 1: cell 5,0 is kept for exits"},
	{"duplicate cell", "prop=chest@3,3;light=candle@3,3", "clause 2: cell 3,3 is already taken"},
	{"duplicate default name", "prop=chest@3,3;prop=chest.open@4,3", `clause 2: name "chest" is already used (tell them apart with prop=name:chest@x,y)`},
	{"duplicate given name", "prop=x:chest@3,3;light=x:candle@4,3", `clause 2: name "x" is already used (tell them apart with light=name:candle@x,y)`},
	{"name taken by a default", "prop=chest@3,3;prop=chest:crate@4,3", `clause 2: name "chest" is already used (tell them apart with prop=name:crate@x,y)`},
	{"first error wins", "bg=lava;floor=lava", `clause 1: unknown wall "lava" (want stone, brick, wood, cave, hedge, stars)`},
}

func TestValidateRejects(t *testing.T) {
	for _, c := range rejections {
		if got := Validate(c.spec); got != c.want {
			t.Errorf("%s: Validate(%q)\n got %q\nwant %q", c.rule, c.spec, got, c.want)
		}
	}
}

func TestValidateAccepts(t *testing.T) {
	for _, spec := range []string{
		"",
		"bg=cave",
		"floor=moss;bg=hedge",
		"prop=chest@3,3",
		"prop=chest.open@3,3;prop=lid:chest.closed@4,3",
		"light=torch@2,0;light=t2:torch.out@9,0",
		"prop=a:table@0,1;prop=abcdefghijkl:chair@11,7",
		"prop=bookshelf@0,0;prop=window@2,0;prop=banner@4,0;prop=clock@7,0;prop=map@9,0;prop=plant@11,0",
	} {
		if got := Validate(spec); got != "" {
			t.Errorf("Validate(%q) = %q, want valid", spec, got)
		}
	}
}

// freeCells returns the first n cells a prop may stand on, as "x,y".
func freeCells(n int) []string {
	var out []string
	for cell := 0; cell < Cols*Rows && len(out) < n; cell++ {
		if exitCells[cell] != 'x' {
			out = append(out, strconv.Itoa(cell%Cols)+","+strconv.Itoa(cell/Cols))
		}
	}
	return out
}

func TestValidateLimits(t *testing.T) {
	var clauses []string
	for i, at := range freeCells(MaxClauses + 1) {
		clauses = append(clauses, "prop=r"+strconv.Itoa(i)+":rock@"+at)
	}
	if got := Validate(strings.Join(clauses[:MaxClauses], ";")); got != "" {
		t.Errorf("%d clauses: %q, want valid", MaxClauses, got)
	}
	if got := Validate(strings.Join(clauses, ";")); got != "more than 24 clauses" {
		t.Errorf("%d clauses: %q", MaxClauses+1, got)
	}
	// The 25th clause is not read, so even an empty one is "too many".
	if got := Validate(strings.Join(clauses[:MaxClauses], ";") + ";"); got != "more than 24 clauses" {
		t.Errorf("%d clauses and a trailing ';': %q", MaxClauses, got)
	}

	var max string
	for _, f := range parityScenes {
		if f.name == "max" {
			max = f.spec
		}
	}
	if len(max) != MaxSpec || len(strings.Split(max, ";")) != MaxClauses {
		t.Fatalf("the max fixture is %d bytes, %d clauses", len(max), len(strings.Split(max, ";")))
	}
	if got := Validate(max); got != "" {
		t.Errorf("a %d-byte spec: %q, want valid", MaxSpec, got)
	}
	if got := Validate(max + "x"); got != "longer than 512 bytes" {
		t.Errorf("a %d-byte spec: %q", MaxSpec+1, got)
	}
	if got := Validate(strings.Repeat(";", 100000)); got != "longer than 512 bytes" {
		t.Errorf("a 100000-byte spec: %q", got)
	}
}

// Exactly the twelve cells §5.3 draws exits on are kept from props and
// lights; every other cell takes one.
func TestValidateExitCells(t *testing.T) {
	want := map[string]bool{
		"5,0": true, "6,0": true, // north
		"1,0": true, "3,0": true, "8,0": true, "10,0": true, // arches
		"5,7": true, "6,7": true, // south
		"11,4": true, // east
		"0,4":  true, // west
		"1,1":  true, // up
		"10,6": true, // down
	}
	for y := 0; y < Rows; y++ {
		for x := 0; x < Cols; x++ {
			at := strconv.Itoa(x) + "," + strconv.Itoa(y)
			for _, spec := range []string{"prop=chest@" + at, "light=candle@" + at} {
				got := Validate(spec)
				if want[at] && got != "clause 1: cell "+at+" is kept for exits" {
					t.Errorf("Validate(%q) = %q, want the cell kept for exits", spec, got)
				}
				if !want[at] && got != "" {
					t.Errorf("Validate(%q) = %q, want valid", spec, got)
				}
			}
		}
	}
}

// Every sprite and state in the vocabulary can be placed, with the right key.
func TestValidateVocabulary(t *testing.T) {
	for _, name := range Sprites() {
		key, wrong := "prop", "light"
		if art, _, _ := find(name, len(name)); art >= artLights {
			key, wrong = "light", "prop"
		}
		looks := []string{name}
		for _, st := range States(name) {
			looks = append(looks, name+"."+st)
		}
		for _, l := range looks {
			if got := Validate(key + "=" + l + "@3,3"); got != "" {
				t.Errorf("%s=%s: %q", key, l, got)
			}
			if Validate(wrong+"="+l+"@3,3") == "" {
				t.Errorf("%s=%s was accepted", wrong, l)
			}
		}
	}
	for _, w := range Walls() {
		if got := Validate("bg=" + w); got != "" {
			t.Errorf("bg=%s: %q", w, got)
		}
	}
	for _, f := range Floors() {
		if got := Validate("floor=" + f); got != "" {
			t.Errorf("floor=%s: %q", f, got)
		}
	}
}

// ---------------------------------------------------------------------------
// Fuzz

// rng is a small deterministic generator (Knuth's MMIX LCG), so that a
// failure reproduces.
type rng struct{ s uint64 }

func (g *rng) intn(n int) int {
	g.s = g.s*6364136223846793005 + 1442695040888963407
	return int(g.s>>33) % n
}

// alphabet leans toward the bytes specs are made of, so that random input
// gets past the first clause often enough to exercise the rest.
const alphabet = "abcdeghiklmnoprstuw0123456789012345;;;===:::@@@,,,..." +
	" A_-!\"<>&\t\x00\x7f\xc3\xa9\xff"

var seeds = []string{
	"bg=brick;floor=wood;prop=bookshelf@0,0;prop=window@2,0;prop=table@3,3;prop=chair@2,3;prop=chest@9,2;prop=lever@7,5;prop=rug@5,4;prop=plant@11,1;light=torch@4,0;light=candle@3,4",
	"prop=lever.down@2,2;prop=lid:chest.open@3,2;light=lamp:candle.out@4,2;prop=gear.turning@5,2",
	"bg=stars;floor=tile;prop=portal.active@11,2;prop=crystal.glow@11,1;prop=cauldron.bubbling@1,6",
	"light=lantern@9,6;prop=fountain@4,4;prop=well@5,5;prop=a1:rock@0,7",
}

// mutate makes one to three random byte edits to s.
func (g *rng) mutate(s string) string {
	for n := 1 + g.intn(3); n > 0; n-- {
		i := 0
		if len(s) > 0 {
			i = g.intn(len(s))
		}
		c := string(alphabet[g.intn(len(alphabet))])
		switch g.intn(5) {
		case 0: // delete
			if len(s) > 0 {
				s = s[:i] + s[i+1:]
			}
		case 1: // insert
			s = s[:i] + c + s[i:]
		case 2: // replace
			if len(s) > 0 {
				s = s[:i] + c + s[i+1:]
			}
		case 3: // repeat a stretch
			j := i + g.intn(24)
			if j > len(s) {
				j = len(s)
			}
			s = s[:j] + s[i:j] + s[j:]
		default: // move a digit
			s = s[:i] + strconv.Itoa(g.intn(14)) + s[i:]
		}
	}
	return s
}

// shuffle edits s a clause at a time, which mostly keeps it valid: it drops,
// repeats or swaps clauses, or moves a piece somewhere at random.
func (g *rng) shuffle(s string) string {
	cl := strings.Split(s, ";")
	i, j := g.intn(len(cl)), g.intn(len(cl))
	switch g.intn(4) {
	case 0:
		cl = append(cl[:i], cl[i+1:]...)
	case 1:
		cl = append(cl, cl[i])
	case 2:
		cl[i], cl[j] = cl[j], cl[i]
	default:
		if k := strings.IndexByte(cl[i], '@'); k >= 0 {
			cl[i] = cl[i][:k+1] + strconv.Itoa(g.intn(Cols+1)) + "," + strconv.Itoa(g.intn(Rows+1))
		}
	}
	return strings.Join(cl, ";")
}

// junk returns up to 63 random bytes of the alphabet.
func (g *rng) junk() string {
	b := make([]byte, g.intn(64))
	for i := range b {
		b[i] = alphabet[g.intn(len(alphabet))]
	}
	return string(b)
}

// checkReason reports what is wrong with a rejection reason, if anything:
// reasons are shown to players, so they must be short printable ASCII that
// names the clause at fault.
func checkReason(why string) string {
	if why == "longer than 512 bytes" || why == "more than 24 clauses" {
		return ""
	}
	if !strings.HasPrefix(why, "clause ") || len(why) > 160 {
		return "malformed"
	}
	for i := 0; i < len(why); i++ {
		if why[i] < ' ' || why[i] > '~' {
			return "not printable ASCII"
		}
	}
	return ""
}

// forbidden returns the offset of the first control character or U+FFFD
// (the mark of invalid UTF-8) in s, or -1. It walks bytes because the
// strings functions are slow in the VM.
func forbidden(s string) int {
	for i := 0; i < len(s); i++ {
		if s[i] < ' ' || s[i] == 0x7f || s[i] == 0xef && i+2 < len(s) && s[i+1] == 0xbf && s[i+2] == 0xbd {
			return i
		}
	}
	return -1
}

// Validate never panics and explains every rejection; an accepted spec
// lists its pieces and draws.
func TestFuzz(t *testing.T) {
	g := &rng{s: 1}
	accepted, drawn := 0, 0
	for i := 0; i < 1200; i++ {
		var spec string
		switch i % 3 {
		case 0:
			spec = g.junk()
		case 1:
			spec = g.shuffle(g.shuffle(seeds[g.intn(len(seeds))]))
		default:
			spec = g.mutate(seeds[g.intn(len(seeds))])
		}
		why := Validate(spec)
		if why != "" {
			if bad := checkReason(why); bad != "" {
				t.Errorf("Validate(%q) = %q: %s", spec, why, bad)
			}
			if Props(spec) != nil || ValidState(spec, "chest", "open") {
				t.Errorf("%q is invalid but has props", spec)
			}
			continue
		}
		accepted++
		props := Props(spec)
		if props == nil || len(props) > MaxClauses {
			t.Errorf("Props(%q) = %v", spec, props)
		}
		seen := map[string]bool{}
		for _, p := range props {
			if !isName(p) || seen[p] {
				t.Errorf("Props(%q) has %q", spec, p)
			}
			seen[p] = true
		}
		if drawn < 60 && i%4 == 1 {
			drawn++
			people := []string{g.junk(), g.junk(), "", g.mutate("alice")}
			exits := []string{g.junk(), "north", g.mutate("east"), g.junk(), g.junk(), g.junk()}
			s := SVG(spec, g.mutate("lever=down;chest=open;lamp=out"), exits, people)
			if !strings.HasPrefix(s, svgHead) || !strings.HasSuffix(s, "</svg>") {
				t.Errorf("SVG(%q) is malformed", spec)
			}
			if bad := forbidden(s); bad >= 0 {
				t.Errorf("SVG(%q) has a forbidden character at %d", spec, bad)
			}
		}
	}
	// Make sure the fuzz reached the interesting paths.
	if accepted < 100 || drawn < 30 {
		t.Errorf("only %d specs accepted, %d drawn", accepted, drawn)
	}
	t.Logf("%d of 1200 specs accepted, %d drawn", accepted, drawn)
}

// ---------------------------------------------------------------------------
// Props, ValidState, States, Sprites

func TestProps(t *testing.T) {
	got := Props("bg=stone;prop=lever@2,2;light=lamp:candle@4,2;floor=sand;prop=b2:chest.open@6,2")
	if strings.Join(got, " ") != "lever lamp b2" {
		t.Errorf("Props = %q", got)
	}
	if got := Props(""); got == nil || len(got) != 0 {
		t.Errorf(`Props("") = %#v, want an empty list`, got)
	}
	if got := Props("bg=stone"); got == nil || len(got) != 0 {
		t.Errorf(`Props("bg=stone") = %#v, want an empty list`, got)
	}
	if got := Props("prop=lever@2,2;prop=dragon@3,3"); got != nil {
		t.Errorf("Props of an invalid spec = %q, want nil", got)
	}
}

func TestValidState(t *testing.T) {
	const spec = "prop=lever@2,2;prop=box:chest@3,2;light=candle@4,2;prop=table@5,2"
	for _, c := range []struct {
		prop, state string
		want        bool
	}{
		{"lever", "up", true},
		{"lever", "down", true},
		{"lever", "left", false},
		{"lever", "", false},
		{"box", "open", true},
		{"chest", "open", false}, // the chest is called box
		{"candle", "out", true},
		{"candle", "lit", true},
		{"table", "", false}, // stateless
		{"table", "open", false},
		{"ghost", "up", false},
		{"", "", false},
	} {
		if got := ValidState(spec, c.prop, c.state); got != c.want {
			t.Errorf("ValidState(%s, %s) = %v", c.prop, c.state, got)
		}
	}
	if ValidState("prop=lever@2,2;prop=lever@3,3", "lever", "up") {
		t.Error("ValidState accepted a state on an invalid spec")
	}
}

func TestStates(t *testing.T) {
	want := map[string]string{
		"lever": "up down", "chest": "closed open", "door": "closed open",
		"book": "closed open", "crystal": "dim glow", "window": "day night",
		"cauldron": "cold bubbling", "gear": "still turning", "portal": "dormant active",
		"warden": "awake asleep", "cat": "asleep awake", "owl": "awake asleep",
		"candle": "lit out", "torch": "lit out", "lantern": "lit out",
	}
	for _, s := range Sprites() {
		got := strings.Join(States(s), " ")
		if got != want[s] {
			t.Errorf("States(%q) = %q, want %q", s, got, want[s])
		}
	}
	for _, s := range []string{"table", "dragon", "", "stone", "avatar", "trapdoor", "chest.open"} {
		if got := States(s); got != nil {
			t.Errorf("States(%q) = %q, want nil", s, got)
		}
	}
	// The result is the caller's to change.
	States("chest")[0] = "smashed"
	if States("chest")[0] != "closed" {
		t.Error("States shares its result")
	}
}

func TestSprites(t *testing.T) {
	// §5.4's vocabulary.
	const vocab = "lever chest door book crystal window cauldron gear portal bookshelf " +
		"table chair rug barrel crate fountain telescope globe plant signpost " +
		"noticeboard anvil pipe clock bed statue altar skull key map banner " +
		"mushroom rock well warden cat owl frog mole wisp candle torch lantern"
	got := Sprites()
	want := strings.Fields(vocab)
	if len(got) != len(want) {
		t.Fatalf("Sprites() has %d sprites, want %d", len(got), len(want))
	}
	for i := range got {
		if i > 0 && got[i-1] >= got[i] {
			t.Errorf("Sprites() is not sorted at %q", got[i])
		}
	}
	for _, w := range want {
		if !strings.Contains(", "+strings.Join(got, ", ")+", ", ", "+w+", ") {
			t.Errorf("Sprites() lacks %q", w)
		}
	}
	got[0] = "dragon"
	if Sprites()[0] == "dragon" {
		t.Error("Sprites shares its result")
	}
	if w := strings.Join(Walls(), " "); w != "stone brick wood cave hedge stars" {
		t.Errorf("Walls() = %q", w)
	}
	if f := strings.Join(Floors(), " "); f != "wood stone moss tile carpet sand" {
		t.Errorf("Floors() = %q", f)
	}
}

// ---------------------------------------------------------------------------
// SVG

func TestSVGDocument(t *testing.T) {
	s := SVG("", "", nil, nil)
	if !strings.HasPrefix(s, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 192 128" width="576" height="384" shape-rendering="crispEdges"><defs>`) {
		t.Errorf("SVG starts %q", s[:120])
	}
	if !strings.HasSuffix(s, "</svg>") {
		t.Error("SVG does not end with </svg>")
	}
	// Defaults: stone wall, wood floor, each a single pattern.
	if strings.Count(s, "<pattern") != 2 || !strings.Contains(s, `<pattern id="bg"`) || !strings.Contains(s, `<pattern id="floor"`) {
		t.Error("want exactly the bg and floor patterns")
	}
	if s != SVG("bg=stone;floor=wood", "", nil, nil) {
		t.Error("the defaults are not stone and wood")
	}
	if strings.Count(s, `fill="url(#floor)"`) != 1 {
		t.Error("the floor should be one rect")
	}
	// An invalid spec draws the bare default room.
	if SVG("bg=lava;prop=chest@3,3", "", []string{"north"}, []string{"a"}) != SVG("", "", []string{"north"}, []string{"a"}) {
		t.Error("an invalid spec does not draw the default room")
	}
	// Deterministic.
	a := SVG(seeds[0], "lever=down", []string{"north", "hatch"}, []string{"alice", "bob"})
	if a != SVG(seeds[0], "lever=down", []string{"north", "hatch"}, []string{"alice", "bob"}) {
		t.Error("SVG is not deterministic")
	}
}

// One <symbol> per sprite-state used, however often it is used.
func TestSVGSymbols(t *testing.T) {
	s := SVG("prop=chest@2,2;prop=c2:chest@3,2;prop=c3:chest.open@4,2;prop=chair@5,2;prop=k2:chair@6,2", "", nil, []string{"a", "b"})
	for id, uses := range map[string]int{"chest.closed": 2, "chest.open": 1, "chair": 2, "avatar": 2} {
		if n := strings.Count(s, `<symbol id="`+id+`"`); n != 1 {
			t.Errorf("%d symbols for %s", n, id)
		}
		if n := strings.Count(s, `<use href="#`+id+`"`); n != uses {
			t.Errorf("%d uses of %s, want %d", n, id, uses)
		}
	}
	if strings.Count(s, "<symbol") != 4 {
		t.Errorf("%d symbols, want 4", strings.Count(s, "<symbol"))
	}
}

// Every sprite-state draws, and the living ones (and only those) move.
func TestSVGEverySprite(t *testing.T) {
	moving := map[string]bool{
		"candle.lit": true, "torch.lit": true, "lantern.lit": true, "crystal.glow": true,
		"portal.active": true, "gear.turning": true, "fountain": true, "cauldron.bubbling": true,
		"warden.asleep": true, "cat.asleep": true, "owl.asleep": true, "wisp": true,
	}
	for _, name := range Sprites() {
		key := "prop"
		if art, _, _ := find(name, len(name)); art >= artLights {
			key = "light"
		}
		looks := []string{name}
		if st := States(name); st != nil {
			looks = nil
			for _, x := range st {
				looks = append(looks, name+"."+x)
			}
		}
		for _, id := range looks {
			s := SVG(key+"="+id+"@3,3", "", nil, nil)
			if strings.Count(s, `<symbol id="`+id+`"`) != 1 || !strings.Contains(s, `<use href="#`+id+`" x="48" y="48"/>`) {
				t.Errorf("%s is not drawn", id)
			}
			if got := strings.Contains(s, "<animate"); got != moving[id] {
				t.Errorf("%s: animated = %v", id, got)
			}
		}
	}
}

func TestSVGState(t *testing.T) {
	const spec = "prop=lever@2,2;prop=box:chest@3,2;light=candle@4,2;prop=table@5,2"
	for _, c := range []struct{ state, want, not string }{
		{"", "lever.up", "lever.down"},
		{"lever=down", "lever.down", "lever.up"},
		{"lever=down;lever=up", "lever.up", "lever.down"},
		{"lever=sideways", "lever.up", "lever.down"},
		{"box=open", "chest.open", "chest.closed"},
		{"chest=open", "chest.closed", "chest.open"}, // no piece is called chest
		{"candle=out", "candle.out", "candle.lit"},
		{"table=open;=;;lever;=down;candle=", "candle.lit", "lever.down"},
		{strings.Repeat("lever=up;", MaxPairs) + "lever=down", "lever.up", "lever.down"},
		{strings.Repeat("x=y;", MaxPairs-1) + "lever=down", "lever.down", "lever.up"},
	} {
		s := SVG(spec, c.state, nil, nil)
		if !strings.Contains(s, `id="`+c.want+`"`) || strings.Contains(s, `id="`+c.not+`"`) {
			t.Errorf("state %q: want %s, not %s", c.state, c.want, c.not)
		}
	}
	// The spec's own state is the default the scene state overrides.
	if !strings.Contains(SVG("prop=lever.down@2,2", "", nil, nil), `id="lever.down"`) {
		t.Error("prop=lever.down is not drawn down")
	}
	if !strings.Contains(SVG("prop=lever.down@2,2", "lever=up", nil, nil), `id="lever.up"`) {
		t.Error("lever=up does not override prop=lever.down")
	}
}

func TestSVGExits(t *testing.T) {
	cases := []struct {
		exit, id, at string
	}{
		{"north", "doorway", `x="80" y="0"`},
		{"south", "exit.south", `x="80" y="112"`},
		{"east", "exit.east", `x="176" y="64"`},
		{"west", "exit.west", `x="0" y="64"`},
		{"up", "ladder", `x="16" y="16"`},
		{"down", "trapdoor.open", `x="160" y="96"`},
	}
	for _, c := range cases {
		s := SVG("", "", []string{c.exit, c.exit}, nil)
		if strings.Count(s, `<use href="#`+c.id+`" `+c.at+`/>`) != 1 {
			t.Errorf("%s is not drawn once as %s at %s", c.exit, c.id, c.at)
		}
	}
	// Other exits are named arches: the back wall's four first, then the
	// places of the compass exits the room lacks.
	s := SVG("", "", []string{"hatch", "north", "a", "hatch", "", "b", "c", "d"}, nil)
	for _, want := range []string{
		`<use href="#arch" x="16" y="0"><title>hatch</title></use>`,
		`<use href="#arch" x="48" y="0"><title>a</title></use>`,
		`<use href="#arch" x="128" y="0"><title>b</title></use>`,
		`<use href="#arch" x="160" y="0"><title>c</title></use>`,
		`<use href="#arch" x="0" y="64"><title>d</title></use>`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("missing %s", want)
		}
	}
	if strings.Count(s, `href="#arch"`) != 5 || strings.Contains(s, "more") {
		t.Error("want five arches")
	}
	// Twelve named exits fill all twelve exit cells.
	var twelve []string
	for i := 0; i < 12; i++ {
		twelve = append(twelve, "way"+strconv.Itoa(i))
	}
	s = SVG("", "", twelve, nil)
	for cell := 0; cell < Cols*Rows; cell++ {
		at := `<use href="#arch" x="` + strconv.Itoa(cell%Cols*Tile) + `" y="` + strconv.Itoa(cell/Cols*Tile) + `">`
		if strings.Contains(s, at) != (exitCells[cell] == 'x') {
			t.Errorf("cell %d,%d: arch %v", cell%Cols, cell/Cols, strings.Contains(s, at))
		}
	}
	// More named exits than free cells: the last free one shows the rest.
	overflows := []struct {
		exits       []string
		arches      int
		more, title string
	}{
		{[]string{"north", "south", "east", "west", "up", "down", "a", "b", "c", "d"}, 4, "", ""},
		{[]string{"north", "south", "east", "west", "up", "down", "a", "b", "c", "d", "e"}, 4, "+2 more",
			`<use href="#arch" x="160" y="0"><title>2 more exits: d, e</title></use>`},
		{append([]string{"north", "south"}, twelve[:11]...), 8, "+4 more",
			`<use href="#arch" x="160" y="96"><title>4 more exits: way7, way8, way9, way10</title></use>`},
		{append(twelve, "x", "y", "way3", "z"), 12, "+4 more",
			`<use href="#arch" x="96" y="0"><title>4 more exits: way11</title></use>`},
	}
	for i, c := range overflows {
		s := SVG("", "", c.exits, nil)
		if n := strings.Count(s, `href="#arch"`); n != c.arches {
			t.Errorf("case %d: %d arches, want %d", i, n, c.arches)
		}
		if !strings.Contains(s, c.title) || hasBadge(s) != (c.more != "") {
			t.Errorf("case %d: want %q, %s", i, c.more, c.title)
		}
	}
	// Two arches' labels in one row never touch.
	s = SVG("", "", twelve, nil)
	ps := pills(s)
	for i, p := range ps {
		for _, q := range ps[:i] {
			if p[1] == q[1] && p[0] <= q[0]+q[2] && q[0] <= p[0]+p[2] {
				t.Errorf("labels at %v and %v touch", p, q)
			}
		}
	}
}

// avatar is one drawn player: cell, colour and name.
type avatar struct {
	x, y        int
	color, name string
}

func avatars(s string) []avatar {
	var out []avatar
	parts := strings.Split(s, `<use href="#avatar" x="`)
	for _, p := range parts[1:] {
		f := strings.Split(p, `"`) // 0 x, 2 y, 4 colour
		x, _ := strconv.Atoi(f[0])
		y, _ := strconv.Atoi(f[2])
		name := "" // no title for a name with nothing to show
		if end := strings.IndexByte(p, '>'); p[end-1] != '/' {
			name = p[end+8 : strings.Index(p, "</title>")]
		}
		out = append(out, avatar{x / Tile, y / Tile, f[4], name})
	}
	return out
}

func TestSVGPeople(t *testing.T) {
	const spec = "prop=chest@3,3;prop=rug@4,3;prop=plant@5,3"
	names := []string{"alice", "bob", "carol", "dave", "erin", "frank", "grace", "heidi"}
	s := SVG(spec, "", []string{"north", "south", "east", "west", "up", "down"}, names)
	got := avatars(s)
	if len(got) != MaxPeople {
		t.Fatalf("%d avatars", len(got))
	}
	tints := []string{"#e0603a", "#5f9a4e", "#f2b84b", "#b07ad8", "#7fb8d8", "#e88aa8", "#d9c9a8", "#4fc0a8",
		"#a6d64e", "#4f86e0", "#d45fb4", "#f2efe6"}
	for i, a := range got {
		cell := a.y*Cols + a.x
		if a.y < 1 || a.y >= Rows || exitCells[cell] == 'x' || (a.y == 3 && a.x >= 3 && a.x <= 5) {
			t.Errorf("%s stands on %d,%d", a.name, a.x, a.y)
		}
		// Room enough here for everyone to keep a cell apart.
		for _, b := range got[:i] {
			if a.x-b.x <= 1 && b.x-a.x <= 1 && a.y-b.y <= 1 && b.y-a.y <= 1 {
				t.Errorf("%s is next to someone at %d,%d", a.name, a.x, a.y)
			}
		}
		// The tint is the name's alone.
		if want := tints[(fnv1a32(a.name)>>16)%12]; a.color != want {
			t.Errorf("%s wears %s, want %s", a.name, a.color, want)
		}
		// People are drawn in the order of their hashes.
		if i > 0 && fnv1a32(got[i-1].name) > fnv1a32(a.name) {
			t.Errorf("%s drawn after %s", a.name, got[i-1].name)
		}
	}
	if strings.Contains(s, `<path fill="#f2b84b" d="M181 120`) {
		t.Error("a badge with no one left out")
	}
	// The order they are listed in changes nothing.
	rev := make([]string, len(names))
	for i, n := range names {
		rev[len(names)-1-i] = n
	}
	if SVG(spec, "", nil, names) != SVG(spec, "", nil, rev) {
		t.Error("the order of the list moved someone")
	}

	// The ninth and later players show as a gold "+N".
	s = SVG(spec, "", nil, append(names, "ivan", "judy"))
	if len(avatars(s)) != MaxPeople || !strings.Contains(s, `<path fill="#f2b84b" d="M181 120`) {
		t.Error("want eight avatars and a +2 badge")
	}
	// Alone, everyone stands at home when home is clear: free, and under
	// neither a piece nor an exit.
	for _, name := range append(names, "ivan", "judy", "Zoë", "x", "a-very-long-name") {
		home := Cols + int(fnv1a32(name)%((Rows-1)*Cols))
		var r room
		r.parse(spec)
		if r.taken[home] || exitCells[home] == 'x' || r.taken[home-Cols] || exitCells[home-Cols] == 'x' {
			continue
		}
		a := avatars(SVG(spec, "", nil, []string{name}))[0]
		if a.y*Cols+a.x != home {
			t.Errorf("%s at %d,%d, not at home %d,%d", name, a.x, a.y, home%Cols, home/Cols)
		}
	}
	// Someone whose home is taken stands next to it.
	for _, name := range names {
		home := Cols + int(fnv1a32(name)%((Rows-1)*Cols))
		if exitCells[home] == 'x' {
			continue
		}
		a := avatars(SVG("prop=rock@"+strconv.Itoa(home%Cols)+","+strconv.Itoa(home/Cols), "", nil, []string{name}))[0]
		if dx, dy := a.x-home%Cols, a.y-home/Cols; dx*dx+dy*dy > 2 {
			t.Errorf("%s at %d,%d, far from home %d,%d", name, a.x, a.y, home%Cols, home/Cols)
		}
	}
}

func TestSVGEscapes(t *testing.T) {
	people := []string{`<script>&"'`, "a\x00b‮c​d", "\xff\xfe", strings.Repeat("long", 1000), "Zoë"}
	exits := []string{`"><x y='1'>&`, "\x00", "naïve"}
	s := SVG("", "", exits, people)
	for _, bad := range []string{"<script", "<x ", "\x00", "‮", "​", "�", "\xff", "'1'"} {
		if strings.Contains(s, bad) {
			t.Errorf("SVG lets %q through", bad)
		}
	}
	for _, want := range []string{
		"<title>&lt;script&gt;&amp;&quot;&#39;</title>",
		"<title>abcd</title>",
		"<title>" + strings.Repeat("long", 4) + "</title>",
		"<title>Zoë</title>",
		"<title>&quot;&gt;&lt;x y=&#39;1&#39;&gt;&amp;</title>",
		"<title>naïve</title>",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("missing %s", want)
		}
	}
	// Every element is closed: the SVG is well-formed whatever the names.
	if strings.Count(s, "<title>") != strings.Count(s, "</title>") {
		t.Error("unbalanced titles")
	}
}

// Whatever SVG is handed, it draws something well-formed.
func TestSVGNeverPanics(t *testing.T) {
	many := make([]string, 1000)
	for i := range many {
		many[i] = strconv.Itoa(i)
	}
	for _, c := range []struct {
		spec, state   string
		exits, people []string
	}{
		{"", "", nil, nil},
		{"\xff", "\xff", []string{"\xff"}, []string{"\xff"}},
		{strings.Repeat("prop=chest@3,3;", 1000), strings.Repeat("=;", 1000), many, many},
		{"prop=lever@2,2", "lever=down=up;lever==;;=", []string{""}, []string{""}},
	} {
		s := SVG(c.spec, c.state, c.exits, c.people)
		if !strings.HasPrefix(s, "<svg ") || !strings.HasSuffix(s, "</svg>") {
			t.Errorf("SVG(%.40q) is malformed", c.spec)
		}
	}
}

// ---------------------------------------------------------------------------
// Labels, placement, hostile text

// pills returns the label backgrounds of s as [x, y, width] boxes, read
// back from the pill path's "Mx yhWv7h-W" subpaths.
func pills(s string) [][3]int {
	const mark = `<path fill="#14101a" fill-opacity=".6" d="`
	i := strings.Index(s, mark)
	if i < 0 {
		return nil
	}
	d := s[i+len(mark):]
	d = d[:strings.IndexByte(d, '"')]
	var out [][3]int
	for _, sub := range strings.Split(d, "M")[1:] {
		f := strings.FieldsFunc(sub, func(r rune) bool { return r == ' ' || r == 'h' || r == 'v' })
		x, _ := strconv.Atoi(f[0])
		y, _ := strconv.Atoi(f[1])
		w, _ := strconv.Atoi(f[2])
		out = append(out, [3]int{x, y, w})
	}
	return out
}

// Every label, wherever its avatar or arch stands, keeps its whole pill a
// pixel inside the canvas; names of arches side by side never touch.
func TestSVGLabelsInside(t *testing.T) {
	// These names land in columns 0 and 11 of an empty room (see the
	// "edges" parity fixture).
	people := []string{"quintessa", "evangeline", "octavia", "yolanda", "WWWWWWWW", "a", "mmmmmmmmmmmm", "x", "overflow"}
	exits := []string{"wwwwwwww", "mmmmmmmm", "north", "hhhhhhhh", "zzzzzzzz"}
	s := SVG("", "", exits, people)
	ps := pills(s)
	if len(ps) != 4+MaxPeople+1 {
		t.Fatalf("%d pills, want %d", len(ps), 4+MaxPeople+1)
	}
	edges := map[int]bool{}
	for _, p := range ps {
		x, y, w := p[0], p[1], p[2]
		if x < 1 || y < 1 || x+w > Cols*Tile-1 || y+7 > Rows*Tile-1 {
			t.Errorf("pill at %d,%d (%d wide) touches the canvas edge", x, y, w)
		}
		edges[x] = true
		edges[x+w] = true
	}
	if !edges[1] || !edges[Cols*Tile-1] {
		t.Error("no label reached either side: the fixture names have moved")
	}
	// The four arch names, 8 letters each, each in its own stretch of wall.
	archEdge := [...]int{1, 40, 96, 152, Cols*Tile - 1}
	for i := 0; i < 4; i++ {
		p := ps[i]
		if p[0] < archEdge[i] || p[0]+p[2] > archEdge[i+1] {
			t.Errorf("arch %d's name spans %d..%d, outside %d..%d", i, p[0], p[0]+p[2], archEdge[i], archEdge[i+1])
		}
	}
	// A badge for any count stays inside too.
	many := make([]string, 123456)
	for i := range many {
		many[i] = "p"
	}
	ps = pills(SVG("", "", nil, many))
	if b := ps[len(ps)-1]; b[0]+b[2] > Cols*Tile-1 || b[1]+7 > Rows*Tile-1 {
		t.Errorf("the +N badge pill at %v leaves the canvas", b)
	}
}

// With room to spare, no avatar stands just below a piece or an exit cell
// (its label would hide the prop's base), and none stands under the "+N"
// badge; a crowded room still places everyone.
func TestSVGPeopleAvoidProps(t *testing.T) {
	const spec = "prop=fountain@4,3;prop=statue@5,3;prop=well@6,3;prop=plant@7,3;prop=bed@4,5;prop=chair@5,5;" +
		"prop=table@6,5;prop=anvil@7,5;prop=window@4,0;prop=banner@7,0;light=torch@2,0;prop=b2:banner@9,0"
	var r room
	r.parse(spec)
	for _, names := range [][]string{
		{"alice", "bob", "carol", "dave", "erin", "frank", "grace", "heidi", "ivan"},
		{"wren", "moss", "elio", "quill", "fern", "rue", "sage", "tansy", "yarrow", "zinnia"},
	} {
		got := avatars(SVG(spec, "", nil, names))
		if len(got) != MaxPeople {
			t.Fatalf("%d avatars", len(got))
		}
		for i, a := range got {
			above := (a.y-1)*Cols + a.x
			if r.taken[above] || exitCells[above] == 'x' {
				t.Errorf("%s stands under a piece or exit at %d,%d", names[i], a.x, a.y)
			}
			if a.x == Cols-1 && a.y == Rows-1 {
				t.Errorf("%s stands under the +N badge", names[i])
			}
		}
	}
	// The probe prefers, but does not insist: in a room with no cell clear
	// of pieces above, the eight still find floor.
	var cl []string
	for i, at := range []string{"0,1", "2,1", "3,1", "4,1", "5,1", "6,1", "7,1", "8,1", "9,1", "10,1", "11,1",
		"0,3", "1,3", "2,3", "3,3", "4,3", "5,3", "6,3", "7,3", "8,3", "9,3", "10,3", "11,3"} {
		cl = append(cl, "prop=r"+strconv.Itoa(i)+":rock@"+at)
	}
	crowded := strings.Join(cl, ";")
	if why := Validate(crowded); why != "" {
		t.Fatal(why)
	}
	got := avatars(SVG(crowded, "", nil, []string{"alice", "bob", "carol", "dave", "erin", "frank", "grace", "heidi"}))
	if len(got) != MaxPeople {
		t.Fatalf("%d avatars in the crowded room", len(got))
	}
	r.parse(crowded)
	seen := map[int]bool{}
	for _, a := range got {
		cell := a.y*Cols + a.x
		if r.taken[cell] || exitCells[cell] == 'x' || seen[cell] {
			t.Errorf("an avatar stands on %d,%d", a.x, a.y)
		}
		seen[cell] = true
	}
}

// hostile holds characters a name must never smuggle into the SVG as they
// are, mixed with ones it may.
var hostile = []string{
	"<", ">", "&", `"`, "'", "&amp;", "]]>", "<!--", "\x00", "\t", "\n", "\r", "\x1b", "\x7f", "\u0085",
	"\u061c", "\u200b", "\u200d", "\u200e", "\u200f", "\u2028", "\u2029", "\u202a", "\u202e", "\u2060",
	"\u2064", "\u2066", "\u2069", "\ufeff", "\ufdd0", "\ufffe", "\uffff", "\U0001fffe", "\xff", "\xc3",
	"\xed\xa0\x80", "\ufffd", "\u00e9", "\u540d", "\U0001f407", "a", "Z", "0", " ", "-", ";", "=", "@", "#", "/",
}

// banned reports a character the SVG must not contain: a control, an
// invalid or noncharacter, a line or paragraph separator, or an invisible
// format character. It is written out separately from dropped on purpose.
func banned(r rune) bool {
	switch {
	case r < 0x20, r >= 0x7f && r <= 0x9f, r == 0xfffd, r == 0xfeff, r == 0x061c:
		return true
	case r >= 0x200b && r <= 0x200f, r == 0x2028, r == 0x2029, r >= 0x202a && r <= 0x202e:
		return true
	case r >= 0x2060 && r <= 0x2064, r >= 0x2066 && r <= 0x2069:
		return true
	case r >= 0xfdd0 && r <= 0xfdef, r&0xfffe == 0xfffe:
		return true
	}
	return false
}

// tags are the elements SVG writes; anything else after a "<" is injected.
var tags = []string{"svg ", "/svg>", "defs>", "/defs>", "symbol ", "/symbol>", "pattern ", "/pattern>",
	"path ", "/path>", "rect ", "use ", "/use>", "title>", "/title>", "g>", "g ", "/g>", "animate ",
	"animateTransform ", "radialGradient ", "/radialGradient>", "stop ", "circle ", "/circle>"}

// wellFormed returns what is wrong with s, or "". Text only ever lands
// after the definitions (whose art the parity test pins), so it reads from
// there on: the VM walks strings slowly.
func wellFormed(s string) string {
	if !strings.HasPrefix(s, svgHead) || !strings.HasSuffix(s, "</svg>") {
		return "not an svg document"
	}
	s = s[strings.Index(s, "</defs>"):]
	for i, r := range s {
		if banned(r) {
			return "banned character U+" + strconv.FormatInt(int64(r), 16) + " at " + strconv.Itoa(i)
		}
	}
	quotes := 0
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			quotes++
		case '<':
			ok := false
			for _, tag := range tags {
				if strings.HasPrefix(s[i+1:], tag) {
					ok = true
					break
				}
			}
			if !ok {
				return "stray < at " + strconv.Itoa(i) + ": " + s[i:lesser(len(s), i+24)]
			}
		case '&':
			ok := false
			for _, ref := range []string{"&amp;", "&lt;", "&gt;", "&quot;", "&#39;"} {
				if strings.HasPrefix(s[i:], ref) {
					ok = true
					break
				}
			}
			if !ok {
				return "bare & at " + strconv.Itoa(i)
			}
		}
	}
	if quotes%2 != 0 {
		return "unbalanced quotes"
	}
	if strings.Count(s, "<title>") != strings.Count(s, "</title>") {
		return "unbalanced titles"
	}
	for _, p := range pills(s) {
		if p[0] < 1 || p[1] < 1 || p[0]+p[2] > Cols*Tile-1 || p[1]+7 > Rows*Tile-1 {
			return "label pill outside the canvas"
		}
	}
	return ""
}

// hasBadge reports whether s ends with the gold "+N" lettering (sprites use
// the same gold, but only in <defs>).
func hasBadge(s string) bool {
	last := s[strings.LastIndex(s, "<"):]
	if last != "</svg>" {
		return false
	}
	s = s[:len(s)-len(last)]
	return strings.HasPrefix(s[strings.LastIndex(s, "<"):], `<path fill="#f2b84b" d="M`)
}

func lesser(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// name strings together up to n pieces of hostile, deterministically.
func (g *rng) name(n int) string {
	s := ""
	for k := g.intn(n + 1); k > 0; k-- {
		s += hostile[g.intn(len(hostile))]
	}
	return s
}

// Whatever names, exits, specs and states SVG is handed, it never panics,
// draws a well-formed document with every embedded string escaped and every
// dangerous character dropped, and draws the right number of things.
func TestSVGHostile(t *testing.T) {
	g := &rng{s: 7}
	for i := 0; i < 60; i++ {
		var spec string
		switch i % 4 {
		case 0:
			spec = seeds[g.intn(len(seeds))]
		case 1:
			spec = g.mutate(seeds[g.intn(len(seeds))])
		case 2:
			spec = g.name(12)
		default:
			spec = g.shuffle(seeds[g.intn(len(seeds))])
		}
		people := make([]string, g.intn(13))
		for k := range people {
			people[k] = g.name(10)
		}
		exits := make([]string, g.intn(9))
		for k := range exits {
			exits[k] = g.name(6)
			if g.intn(3) == 0 {
				exits[k] = []string{"north", "south", "east", "west", "up", "down"}[g.intn(6)]
			}
		}
		state := g.name(8) + ";" + g.mutate("lever=down;chest=open;lamp=out")
		s := SVG(spec, state, exits, people)
		if bad := wellFormed(s); bad != "" {
			t.Fatalf("SVG(%q, %q, %q, %q): %s", spec, state, exits, people, bad)
		}
		if n := len(avatars(s)); n != len(people) && !(len(people) > MaxPeople && n == MaxPeople) {
			t.Errorf("%d avatars for %d people", n, len(people))
		}
		if badge := hasBadge(s); badge != (len(people) > MaxPeople) {
			t.Errorf("badge %v for %d people", badge, len(people))
		}
		if strings.Count(s, `<use href="#arch"`) > len(exits) {
			t.Error("more arches than exits")
		}
		if i%10 == 0 && s != SVG(spec, state, exits, people) {
			t.Error("SVG is not deterministic")
		}
	}
	// Huge inputs: long names, long lists, a long state.
	long := strings.Repeat("\u202e<&\u2028", 2000)
	many := make([]string, 5000)
	for i := range many {
		many[i] = long[:i%64]
	}
	s := SVG(strings.Repeat("prop=chest@3,3;", 40), strings.Repeat("lever=down;", 5000), many, many)
	if bad := wellFormed(s); bad != "" {
		t.Errorf("huge inputs: %s", bad)
	}
}
