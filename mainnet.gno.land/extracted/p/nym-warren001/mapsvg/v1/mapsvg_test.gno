package mapsvg

import (
	"strconv"
	"strings"
	"testing"
	"unicode/utf8"
)

// hub is the five launch rooms around the Commons.
func hub() (nodes []Node, edges []Edge) {
	nodes = []Node{
		{Slug: "commons", Title: "The Commons", X: 0, Y: 0, Count: 3, Listed: true, Here: true},
		{Slug: "library", Title: "The Library", X: 0, Y: 1, Count: 1, Listed: true},
		{Slug: "tinker", Title: "Tinker's Workshop", X: 1, Y: 0, Listed: true},
		{Slug: "portalhall", Title: "Portal Hall", X: -1, Y: 0, Count: 2, Listed: true},
		{Slug: "observatory", Title: "The Observatory", X: 1, Y: 1, Listed: true},
	}
	edges = []Edge{
		{"commons", "library"}, {"library", "commons"},
		{"commons", "tinker"}, {"commons", "portalhall"},
		{"library", "observatory"},
	}
	return nodes, edges
}

// tags this package writes; anything else in the output is an injection.
var tags = map[string]bool{
	"svg": true, "defs": true, "radialGradient": true, "stop": true, "pattern": true,
	"g": true, "rect": true, "path": true, "circle": true, "use": true, "text": true,
	"animate": true, "animateMotion": true, "animateTransform": true,
}

// wellFormed returns "" if svg is a well-formed document made only of the
// tags above, with valid UTF-8, no control characters and every & starting
// an entity; otherwise the first problem.
func wellFormed(svg string) string {
	if !utf8.ValidString(svg) {
		return "invalid UTF-8"
	}
	if !strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg" `) || !strings.HasSuffix(svg, "</svg>") {
		return "not an svg document"
	}
	var open []string
	for i := 0; i < len(svg); i++ {
		switch c := svg[i]; {
		case c < 0x20:
			return "control byte at " + strconv.Itoa(i)
		case c == '>':
			return "stray > at " + strconv.Itoa(i)
		case c == '&':
			ok := false
			for _, e := range []string{"&amp;", "&lt;", "&gt;", "&quot;", "&#39;"} {
				ok = ok || strings.HasPrefix(svg[i:], e)
			}
			if !ok {
				return "bare & at " + strconv.Itoa(i)
			}
		case c == '<':
			j := strings.IndexByte(svg[i:], '>')
			if j < 0 {
				return "unclosed tag at " + strconv.Itoa(i)
			}
			tag := svg[i+1 : i+j]
			if strings.Count(tag, `"`)%2 != 0 || strings.Contains(tag, "<") {
				return "broken attributes in <" + tag + ">"
			}
			name := strings.TrimSuffix(strings.TrimPrefix(tag, "/"), "/")
			if k := strings.IndexByte(name, ' '); k >= 0 {
				name = name[:k]
			}
			if !tags[name] {
				return "unexpected tag <" + name + ">"
			}
			switch {
			case tag[0] == '/':
				if len(open) == 0 || open[len(open)-1] != name {
					return "mismatched </" + name + ">"
				}
				open = open[:len(open)-1]
			case tag[len(tag)-1] != '/':
				open = append(open, name)
			}
			i += j
		}
	}
	if len(open) != 0 {
		return "unclosed <" + open[len(open)-1] + ">"
	}
	return ""
}

func mustWellFormed(t *testing.T, what, svg string) {
	t.Helper()
	if msg := wellFormed(svg); msg != "" {
		t.Fatalf("%s: %s\n%s", what, msg, svg)
	}
}

func TestClean(t *testing.T) {
	for _, tc := range []struct {
		in, want string
		max      int
		special  bool
	}{
		{"Library", "Library", 36, false},
		{"  The \t\t Old\n\nMill  ", "The Old Mill", 36, false},
		{"a\x00b\x1fc\x7fd\u0085e", "abcde", 36, false},
		{"evil\u202eslug\u2066x\ufeffy\u200f", "evilslugxy", 36, false},
		{"bad\xffbyte\xc3", "badbyte", 36, false},
		{"real \ufffd replacement", "real replacement", 36, false},
		{"line\u2028sep", "line sep", 36, false},
		{"Café Ünder Äpfel", "Café Ünder Äpfel", 36, false},
		{"山の洞窟", "山の洞窟", 36, false},
		{"abcdefghij", "abcde", 5, false},
		{"ab   cd", "ab c", 4, false},
		{"Tinker's", "Tinker's", 36, true},
		{"a & b", "a & b", 36, true},
		{"<b>", "<b>", 36, true},
		{`say "hi"`, `say "hi"`, 36, true},
		{"", "", 36, false},
		{" \t\n ", "", 36, false},
		// The Arabic letter mark is a bidi control too, and every
		// noncharacter goes, in any plane.
		{"a؜b﷐c﷯d\U0001fffee\U0010ffff", "abcde", 36, false},
	} {
		got, special := clean(tc.in, tc.max)
		if got != tc.want || special != tc.special {
			t.Errorf("clean(%q, %d) = %q, %v; want %q, %v", tc.in, tc.max, got, special, tc.want, tc.special)
		}
	}
}

func TestEscape(t *testing.T) {
	if got, want := esc(`<a href="x">&'`), "&lt;a href=&quot;x&quot;&gt;&amp;&#39;"; got != want {
		t.Errorf("esc = %q, want %q", got, want)
	}
	if got := esc("plain words"); got != "plain words" {
		t.Errorf("esc changed plain text: %q", got)
	}
	if got, want := text("  <b>bold</b>\x00 & more", 9), "&lt;b&gt;bold&lt;…"; got != want {
		t.Errorf("text = %q, want %q", got, want)
	}
	// A wide character takes two columns of a caption.
	if got, want := text("これは私のとても長い旅", 10), "これは私…"; got != want {
		t.Errorf("text(wide) = %q, want %q", got, want)
	}
}

func TestCutColumns(t *testing.T) {
	for _, tc := range []struct {
		in   string
		max  int
		want string
	}{
		{"Library", 12, "Library"},
		{"Supercalifragilistic", 12, "Supercalifr…"},
		{"Café Ünder Äpfel", 12, "Café Ünder…"}, // narrow, however many bytes
		{"Библиотека", 12, "Библиотека"},
		{"山山", 4, "山山"},
		{"ab山山", 4, "ab…"}, // the first 山 would leave no column for "…"
		{"地下の大図書館", 12, "地下の大図…"},
		{"🦡🦡🦡🦡🦡🦡🦡🦡", 12, "🦡🦡🦡🦡🦡…"},
		{"ＷＩＤＥ", 6, "ＷＩ…"},
	} {
		if got := cut(tc.in, tc.max); got != tc.want {
			t.Errorf("cut(%q, %d) = %q, want %q", tc.in, tc.max, got, tc.want)
		}
	}
}

func TestLabel(t *testing.T) {
	for _, tc := range []struct {
		title, slug       string
		top, bottom, size string
	}{
		{"Library", "lib", "Library", "", "9"},
		{"The Commons", "", "The", "Commons", "9"},
		{"Tinker's Workshop", "", "Tinker&#39;s", "Workshop", "9"},
		{"The Observatory", "", "The", "Observatory", "6.5"},
		{"Scriptorium", "", "Scriptorium", "", "6.5"},
		{"Lighthouses", "", "Lighthouses", "", "6.5"},
		{"Supercalifragilistic", "", "Supercalifr…", "", "6"},
		{"A Very Long Room Name Indeed", "", "A Very Long", "Room Name I…", "6"},
		{"Abcdefghijklmnop q", "", "Abcdefghijk…", "q", "6"},
		{"Old Mill", "", "Old Mill", "", "9"},
		{"", "den", "den", "", "9"},
		{" \x00 ", "", "?", "", "9"},
		{`<b>"Bad" & 'Co'</b>`, "", "&lt;b&gt;&quot;Bad&quot;", "&amp; &#39;Co&#39;&lt;/b&gt;", "7"},
		// Wide characters (CJK, fullwidth forms, emoji) are about an em
		// across, two columns, and must not spill off the tile.
		{"山の洞窟", "", "山の洞窟", "", "9"},
		{"地下の図書館", "", "地下の図書館", "", "6"},
		{"地下の大図書館", "", "地下の大図…", "", "6"},
		{"🦡🦡🦡🦡🦡🦡🦡🦡", "", "🦡🦡🦡🦡🦡…", "", "6"},
		{"ＷＩＤＥ ＬＡＴＩＮ", "", "ＷＩＤＥ", "ＬＡＴＩＮ", "7"},
		{"山の洞窟 · Cave", "", "山の洞窟", "· Cave", "9"},
		{"Библиотека", "", "Библиотека", "", "7"},
	} {
		top, bottom, f := label(tc.title, tc.slug)
		if top != tc.top || bottom != tc.bottom || f.size != tc.size {
			t.Errorf("label(%q) = %q / %q at %s; want %q / %q at %s",
				tc.title, top, bottom, f.size, tc.top, tc.bottom, tc.size)
		}
	}
}

func TestNumbers(t *testing.T) {
	for _, v := range []int{0, 7, 9, 10, 42, 99, 100, 101, 999, 1000, 1234, 9999, 10000, 123456, -1, -56, -9999, -10000, -77777} {
		if got := num(v); got != strconv.Itoa(v) {
			t.Errorf("num(%d) = %q", v, got)
		}
	}
	for v := -300; v < 3000; v += 7 {
		if got := num(v); got != strconv.Itoa(v) {
			t.Fatalf("num(%d) = %q", v, got)
		}
	}
	for v, want := range map[int]string{-3: "0", 0: "0", 5: ".005", 50: ".05", 120: ".12", 123: ".123", 500: ".5", 999: ".999", 1000: "1", 1500: "1"} {
		if got := frac(v); got != want {
			t.Errorf("frac(%d) = %q, want %q", v, got, want)
		}
	}
	for v, want := range map[int]string{-5: "0.0", 0: "0.0", 7: "0.7", 42: "4.2", 113: "11.3"} {
		if got := tenths(v); got != want {
			t.Errorf("tenths(%d) = %q, want %q", v, got, want)
		}
	}
	for _, tc := range [][3]int{{56, 0, 56}, {0, -112, 112}, {3, 4, 5}, {56, 112, 125}, {-56, 56, 79}, {168, -56, 177}} {
		got := hypot(tc[0], tc[1])
		if int(got) != tc[2] {
			t.Errorf("hypot(%d, %d) = %v, want %d.x", tc[0], tc[1], got, tc[2])
		}
	}
}

func TestAccentNeighboursDiffer(t *testing.T) {
	for x := -9; x <= 9; x++ {
		for y := -9; y <= 9; y++ {
			for _, d := range [][2]int{{1, 0}, {0, 1}, {1, 1}, {1, -1}} {
				if accent(x, y) == accent(x+d[0], y+d[1]) {
					t.Fatalf("(%d,%d) and its neighbour (%d,%d) share a roof colour", x, y, x+d[0], y+d[1])
				}
			}
		}
	}
}

func TestEmpty(t *testing.T) {
	for what, svg := range map[string]string{
		"Map(nil)":         Map(nil, nil),
		"Map(junk edges)":  Map([]Node{}, []Edge{{"a", "b"}, {"", ""}}),
		"Journey(nil)":     Journey(nil, nil, ""),
		"Journey(no room)": Journey(nil, []string{"commons"}, "ada's <journey>"),
	} {
		mustWellFormed(t, what, svg)
		if !strings.Contains(svg, "no rooms yet") || !strings.Contains(svg, `viewBox="0 0 168 `) {
			t.Errorf("%s: not the empty map:\n%s", what, svg)
		}
	}
	if svg := Journey(nil, nil, "<ada>"); !strings.Contains(svg, ">&lt;ada&gt;<") || !strings.Contains(svg, ">0 rooms<") {
		t.Errorf("empty journey caption:\n%s", svg)
	}
}

func TestBounds(t *testing.T) {
	svg := Map([]Node{{Slug: "a", X: -2, Y: -1, Listed: true}, {Slug: "b", X: 3, Y: 4, Listed: true}}, nil)
	mustWellFormed(t, "bounds", svg)
	// 6×6 cells of rooms plus a cell of padding on every side.
	for _, want := range []string{`viewBox="0 0 448 448"`, `width="800" height="800"`, `translate(84 84)`, `translate(364 364)`} {
		if !strings.Contains(svg, want) {
			t.Errorf("missing %s:\n%s", want, svg)
		}
	}
	// One room anywhere: one cell and its padding, shown at twice the size.
	svg = Map([]Node{{Slug: "far", X: 4000, Y: -4000, Listed: true}}, nil)
	for _, want := range []string{`viewBox="0 0 168 168"`, `width="336" height="336"`, `translate(84 84)`} {
		if !strings.Contains(svg, want) {
			t.Errorf("missing %s:\n%s", want, svg)
		}
	}
	// A wide, flat world is scaled to MaxSize and keeps its aspect ratio.
	var row []Node
	for x := 0; x < 20; x++ {
		row = append(row, Node{Slug: "r" + strconv.Itoa(x), X: x, Listed: true})
	}
	if svg := Map(row, nil); !strings.Contains(svg, `viewBox="0 0 1232 168" width="800" height="109"`) {
		t.Errorf("wide map header: %s", svg[:200])
	}
}

func TestHugeCoordinates(t *testing.T) {
	const maxInt = int(^uint(0) >> 1)
	nodes := []Node{
		{Slug: "edge", Title: "Edge", X: MaxCoord, Y: -MaxCoord, Listed: true},
		{Slug: "past", Title: "Past", X: MaxCoord + 1, Listed: true},
		{Slug: "max", Title: "Max", X: maxInt, Y: maxInt, Listed: true},
		{Slug: "min", Title: "Min", X: -maxInt - 1, Y: 3, Listed: true},
		{Slug: "home", Title: "Home", Listed: true},
	}
	svg := Map(nodes, []Edge{{"home", "edge"}, {"home", "max"}, {"min", "home"}})
	mustWellFormed(t, "huge", svg)
	if !strings.Contains(svg, ">Edge<") || !strings.Contains(svg, ">Home<") {
		t.Error("rooms within MaxCoord must be drawn")
	}
	for _, gone := range []string{">Past<", ">Max<", ">Min<"} {
		if strings.Contains(svg, gone) {
			t.Errorf("%s is beyond MaxCoord and must be skipped", gone)
		}
	}
	// home → edge is a portal: one thread.
	if strings.Count(svg, `href="#o"`) != 2 {
		t.Error("the portal between home and edge should mark both rooms")
	}
}

func TestMaxNodesKeepsNearest(t *testing.T) {
	// A 17×17 block centred on the origin, slugs scrambled so that input
	// order, slug order and distance all disagree.
	var nodes []Node
	for i := 0; i < 289; i++ {
		x, y := i%17-8, i/17-8
		nodes = append(nodes, Node{Slug: "n" + strconv.Itoa((i*97)%289+1000), X: x, Y: y, Listed: true})
	}
	p := newPlan(nodes)
	if len(p.tiles) != MaxNodes {
		t.Fatalf("drew %d rooms, want %d", len(p.tiles), MaxNodes)
	}
	kept := map[string]bool{}
	worst, worstSlug := 0, ""
	for _, tl := range p.tiles {
		kept[tl.Slug] = true
		d := tl.X*tl.X + tl.Y*tl.Y
		if d > worst || d == worst && tl.Slug > worstSlug {
			worst, worstSlug = d, tl.Slug
		}
	}
	for _, n := range nodes {
		d := n.X*n.X + n.Y*n.Y
		if !kept[n.Slug] && (d < worst || d == worst && n.Slug < worstSlug) {
			t.Fatalf("dropped %s at distance² %d but kept %s at %d", n.Slug, d, worstSlug, worst)
		}
	}
	if Map(nodes, nil) != Map(nodes, nil) {
		t.Error("cropped map is not deterministic")
	}
}

func TestDuplicates(t *testing.T) {
	nodes := []Node{
		{Slug: "a", Title: "First", Listed: true},
		{Slug: "a", Title: "Second", X: 1, Listed: true},
		{Slug: "b", Title: "Squatter", Listed: true}, // same cell as First
		{Slug: "c", Title: "Third", X: -1, Listed: true},
	}
	svg := Map(nodes, nil)
	mustWellFormed(t, "duplicates", svg)
	if !strings.Contains(svg, ">First<") || !strings.Contains(svg, ">Third<") {
		t.Error("first node of each slug and cell must be drawn")
	}
	if strings.Contains(svg, "Second") || strings.Contains(svg, "Squatter") {
		t.Error("a repeated slug or cell must be skipped")
	}
}

func TestEdges(t *testing.T) {
	nodes := []Node{
		{Slug: "a", X: 0, Y: 0, Listed: true},
		{Slug: "b", X: 1, Y: 0, Listed: true},
		{Slug: "c", X: 1, Y: 1, Listed: true},
		{Slug: "far", X: 4, Y: 0, Listed: true},
	}
	none := Map(nodes, nil)
	if strings.Contains(none, hallCut) || strings.Contains(none, portalLine) {
		t.Error("no edges, yet a corridor was drawn")
	}
	junk := []Edge{{"a", "nowhere"}, {"nowhere", "a"}, {"a", "a"}, {"", ""}, {"ghost", "b"}}
	if got := Map(nodes, junk); got != none {
		t.Error("edges to unknown rooms and self-loops must be ignored")
	}

	svg := Map(nodes, []Edge{{"a", "b"}, {"b", "a"}, {"a", "b"}, {"c", "a"}, {"a", "far"}})
	mustWellFormed(t, "edges", svg)
	// a→b, b→a and a→b are one corridor; c→a (diagonal) is another. Each
	// corridor path is stroked three times.
	if n := strings.Count(svg, "M84 84L140 84"); n != 3 {
		t.Errorf("a–b corridor drawn %d times, want 3 strokes", n)
	}
	if n := strings.Count(svg, "M84 84L140 140"); n != 3 {
		t.Errorf("a–c corridor drawn %d times, want 3 strokes", n)
	}
	// a→far is a portal: a thread from a's portal mark, both rooms marked.
	if !strings.Contains(svg, "M67 64q") || strings.Count(svg, `href="#o"`) != 2 {
		t.Errorf("portal a→far not drawn as a thread between marks:\n%s", svg)
	}
}

func TestRoomDecorations(t *testing.T) {
	nodes := []Node{
		{Slug: "here", Title: "Here", Here: true, Listed: true},
		{Slug: "hidden", Title: "Hidden", X: 1, Count: 2},
		{Slug: "busy", Title: "Busy", X: 2, Count: 4, Listed: true},
		{Slug: "mobbed", Title: "Mobbed", X: 3, Count: 5000, Listed: true},
	}
	svg := Map(nodes, nil)
	mustWellFormed(t, "decorations", svg)
	if strings.Count(svg, `<use href="#h"/>`) != 1 {
		t.Error("exactly the Here room is ringed")
	}
	if strings.Count(svg, `<use href="#v"`) != 1 || !strings.Contains(svg, `color="`+cStone+`"`) {
		t.Error("the unlisted room is veiled under a stone roof")
	}
	for _, want := range []string{">4</text>", ">999</text>"} {
		if !strings.Contains(svg, want) {
			t.Errorf("missing crowd count %s", want)
		}
	}
	// 2 pips (hidden) + 1 with each number.
	if n := strings.Count(svg, `href="#d"`); n != 4 {
		t.Errorf("%d pips, want 4", n)
	}
}

func TestHostileText(t *testing.T) {
	nodes, edges := hub()
	nodes[0].Title = `</text><script>alert(1)</script>`
	nodes[1].Title = "\"/><g onload='x'>&amp;"
	nodes[2].Title = "\x00\x01\x1b[31m\u202eevil\xff\xfe"
	svg := Map(nodes, edges)
	mustWellFormed(t, "hostile", svg)
	if !strings.Contains(svg, "&lt;/text&gt;&lt;") {
		t.Errorf("title not escaped:\n%s", svg)
	}

	// A deterministic stream of nasty titles, slugs and captions.
	alphabet := []string{"a", "Z", " ", "  ", "\t", "\n", "&", "<", ">", "\"", "'", "\x00", "\x1f", "\x7f",
		"\xc2\x85", "\xff", "\xe2\x80\xae", "\xef\xbb\xbf", "é", "山", "🦡", "…", "&amp;", "]]>", "<!--"}
	seed := uint32(7)
	rnd := func(n int) int {
		seed = seed*1664525 + 1013904223
		return int(seed>>8) % n
	}
	word := func() string {
		s := ""
		for k := rnd(24); k > 0; k-- {
			s += alphabet[rnd(len(alphabet))]
		}
		return s
	}
	var many []Node
	var trail []string
	for i := 0; i < 40; i++ {
		n := Node{Slug: word(), Title: word(), X: rnd(9) - 4, Y: rnd(9) - 4, Count: rnd(6), Listed: rnd(3) > 0, Here: rnd(9) == 0}
		many = append(many, n)
		trail = append(trail, n.Slug)
	}
	var links []Edge
	for i := 0; i < 60; i++ {
		links = append(links, Edge{many[rnd(40)].Slug, many[rnd(40)].Slug})
	}
	mustWellFormed(t, "fuzzed map", Map(many, links))
	mustWellFormed(t, "fuzzed journey", Journey(many, trail, word()))
}

func TestDeterministicAndPure(t *testing.T) {
	nodes, edges := hub()
	before := Map(nodes, edges)
	nodesCopy := append([]Node(nil), nodes...)
	trail := []string{"commons", "library", "observatory"}
	j := Journey(nodes, trail, "ada")
	if Map(nodes, edges) != before || Journey(nodes, trail, "ada") != j {
		t.Error("same input, different output")
	}
	for i := range nodes {
		if nodes[i] != nodesCopy[i] {
			t.Error("Map changed its input")
		}
	}
	mustWellFormed(t, "hub map", before)
	mustWellFormed(t, "hub journey", j)
}

// motion extracts the lantern's animateMotion attributes.
func motion(t *testing.T, svg string) (path string, points, times []string) {
	t.Helper()
	i := strings.Index(svg, `<use href="#l"/><animateMotion `)
	if i < 0 {
		t.Fatalf("the lantern does not move:\n%s", svg)
	}
	svg = svg[i:]
	attr := func(name string) string {
		i := strings.Index(svg, " "+name+`="`)
		if i < 0 {
			t.Fatalf("no %s in:\n%s", name, svg)
		}
		rest := svg[i+len(name)+3:]
		return rest[:strings.IndexByte(rest, '"')]
	}
	return attr("path"), strings.Split(attr("keyPoints"), ";"), strings.Split(attr("keyTimes"), ";")
}

func TestJourney(t *testing.T) {
	nodes, _ := hub()
	trail := []string{"commons", "commons", "nowhere", "library", "observatory", "elsewhere", "library", "commons", "tinker"}
	svg := Journey(nodes, trail, "ada's journey")
	mustWellFormed(t, "journey", svg)

	// Repeats and unknown rooms drop out: commons library observatory
	// library commons tinker, six steps, four rooms.
	if !strings.Contains(svg, ">4 rooms<") || !strings.Contains(svg, ">ada&#39;s journey<") {
		t.Errorf("caption:\n%s", svg)
	}
	if !strings.Contains(svg, `<path d="M140 84L140 140L196 140L140 140L140 84L196 84"`) {
		t.Errorf("trail polyline:\n%s", svg)
	}
	// The lantern hangs in the last room (tinker) and walks there from
	// the first, relative to the last.
	if !strings.Contains(svg, `<g transform="translate(196 84)"><use href="#l"/><animateMotion`) {
		t.Errorf("lantern not parked in the last room:\n%s", svg)
	}
	path, points, times := motion(t, svg)
	if path != "M-56 0L-56 56L0 56L-56 56L-56 0L0 0" {
		t.Errorf("motion path %q", path)
	}
	if len(points) != len(times) || len(points) != 2*6 {
		t.Fatalf("%d keyPoints, %d keyTimes, want 12 each", len(points), len(times))
	}
	prevP, prevT := -1.0, -1.0
	for i := range points {
		p, err1 := strconv.ParseFloat(points[i], 64)
		q, err2 := strconv.ParseFloat(times[i], 64)
		if err1 != nil || err2 != nil || p < prevP || q < prevT || p > 1 || q > 1 {
			t.Fatalf("key %d: point %s after %v, time %s after %v", i, points[i], prevP, times[i], prevT)
		}
		prevP, prevT = p, q
	}
	if points[0] != "0" || times[0] != "0" || points[len(points)-1] != "1" || times[len(times)-1] != "1" {
		t.Errorf("keys must run from 0 to 1: %v %v", points, times)
	}
	// Only the visited rooms are lit: portalhall is veiled.
	if n := strings.Count(svg, `<use href="#v" opacity=".6"/>`); n != 1 {
		t.Errorf("%d rooms veiled, want 1", n)
	}
}

// An empty step lifts the pen: home from the observatory draws no line
// back to the commons, and the lantern leaps there without walking.
func TestJourneyLeaps(t *testing.T) {
	nodes, _ := hub()
	trail := []string{"commons", "library", "observatory", "", "commons", "tinker"}
	svg := Journey(nodes, trail, "ada")
	mustWellFormed(t, "leap", svg)
	if !strings.Contains(svg, `<path d="M140 84L140 140L196 140M140 84L196 84"`) || !strings.Contains(svg, ">4 rooms<") {
		t.Errorf("trail with a leap:\n%s", svg)
	}
	path, points, times := motion(t, svg)
	if path != "M-56 0L-56 56L0 56M-56 0L0 0" {
		t.Errorf("motion path %q", path)
	}
	// The leap takes no length: the keyPoints on either side of it agree.
	if len(points) != 2*5 || len(times) != len(points) || points[4] != points[6] || points[0] != "0" || points[len(points)-1] != "1" {
		t.Errorf("keys %v %v", points, times)
	}
	// Leading, doubled and trailing lifts, and a lift back to the same
	// room, change nothing.
	same := Journey(nodes, []string{"", "commons", "library", "", "", "library", "observatory", ""}, "ada")
	if same != Journey(nodes, []string{"commons", "library", "observatory"}, "ada") {
		t.Errorf("lifts that lead nowhere changed the card:\n%s", same)
	}
	// Nothing but leaps: the rooms are lit, no line is drawn and the
	// lantern hangs in the last.
	hops := Journey(nodes, []string{"commons", "", "observatory", "", "tinker"}, "ada")
	mustWellFormed(t, "only leaps", hops)
	if strings.Contains(hops, `stroke-width="12"`) || strings.Contains(hops, `<use href="#l"/><animateMotion`) ||
		!strings.Contains(hops, `<g transform="translate(196 84)"><use href="#l"/></g>`) || !strings.Contains(hops, ">3 rooms<") {
		t.Errorf("a journey of leaps:\n%s", hops)
	}
}

func TestJourneyEdgeCases(t *testing.T) {
	nodes, _ := hub()

	one := Journey(nodes, []string{"library"}, "")
	mustWellFormed(t, "one step", one)
	if strings.Contains(one, `<use href="#l"/><animateMotion`) || !strings.Contains(one, `<use href="#l"/></g>`) || !strings.Contains(one, ">1 room<") {
		t.Errorf("one-step journey:\n%s", one)
	}

	none := Journey(nodes, []string{"nowhere"}, "lost")
	mustWellFormed(t, "no steps", none)
	if strings.Contains(none, `href="#l"`) || !strings.Contains(none, ">0 rooms<") {
		t.Errorf("journey without steps:\n%s", none)
	}

	// Only the last MaxTrail steps count.
	var long []string
	for i := 0; i < 40; i++ {
		long = append(long, "commons", "library")
	}
	long = append(long, "tinker")
	svg := Journey(nodes, long, "pacing")
	mustWellFormed(t, "long", svg)
	path, points, _ := motion(t, svg)
	if n := strings.Count(path, "L"); n != MaxTrail-1 {
		t.Errorf("motion path has %d hops, want %d", n, MaxTrail-1)
	}
	if len(points) != 2*MaxTrail {
		t.Errorf("%d keyPoints, want %d", len(points), 2*MaxTrail)
	}
	// The last 32 start in the library and end in the workshop: the lantern
	// hangs in tinker and the walk starts a cell down and left of it.
	if !strings.Contains(svg, `<g transform="translate(196 84)"><use href="#l"/>`) || !strings.HasPrefix(path, "M-56 56L") {
		t.Errorf("kept the wrong end of the trail: lantern path %q", path)
	}

	// The loop lasts longer the further the lantern walks: half a second
	// more for every extra cell, at the same pace.
	for _, tc := range []struct {
		from, dur string
	}{{"commons", `dur="2.6s"`}, {"portalhall", `dur="3.1s"`}} {
		if svg := Journey(nodes, []string{tc.from, "tinker"}, ""); !strings.Contains(svg, tc.dur) {
			t.Errorf("%s → tinker: want %s", tc.from, tc.dur)
		}
	}

	// A caption longer than the card is cut.
	wide := Journey(nodes, nil, strings.Repeat("a very long title ", 20))
	if !strings.Contains(wide, "…</text>") {
		t.Error("long caption not cut")
	}
}
