package home

import (
	"strconv"
	"strings"
	"testing"

	world "gno.land/r/nym-warren001/world/v1"
)

// Unit tests of the page and its helpers, on reads given here, and in
// TestSceneLive on the test world's reads. The page on the test world is
// tested from outside, in render_test.gno.

// A world as WorldJSON writes it, and the head of a room as RoomJSON does.
const (
	wjLaunched = `{"version":"v1","path":"gno.land/r/nym-warren001/world/v1","admin":"g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",` +
		`"spawn":"gno.land/r/nym-warren001/rooms/commons/v1","policy":"gno.land/r/nym-warren001/stewards/v1","successor":"",` +
		`"offeredPolicy":"","offeredSuccessor":"","rooms":6,"players":1,"items":0,"height":1842396}`
	roomCommons = `{"path":"gno.land/r/nym-warren001/rooms/commons/v1","slug":"commons","title":"The Commons","blurb":"..."}`
)

func TestField(t *testing.T) {
	for _, c := range []struct{ json, key, want string }{
		{wjLaunched, "spawn", "gno.land/r/nym-warren001/rooms/commons/v1"},
		{wjLaunched, "policy", "gno.land/r/nym-warren001/stewards/v1"},
		// "successor" is not found inside "offeredSuccessor", nor "policy"
		// inside "offeredPolicy".
		{wjLaunched, "successor", ""},
		{`{"offeredPolicy":"gno.land/r/x"}`, "policy", ""},
		{wjLaunched, "nope", ""},
		{roomCommons, "slug", "commons"},
		// An escaped value stops at its backslash.
		{`{"slug":"a\"b"}`, "slug", `a\`},
		// No closing quote.
		{`{"slug":"abc`, "slug", ""},
		// A number is not a string.
		{wjLaunched, "rooms", ""},
	} {
		if got := field(c.json, c.key); got != c.want {
			t.Errorf("field(%q, %q) = %q, want %q", c.json, c.key, got, c.want)
		}
	}
}

func TestNumber(t *testing.T) {
	for _, c := range []struct{ json, key, want string }{
		{wjLaunched, "rooms", "6"},
		{wjLaunched, "height", "1842396"},
		{wjLaunched, "items", "0"},
		{wjLaunched, "nope", ""},
		{wjLaunched, "spawn", ""}, // a string is not a number
		{`{"rooms":-1}`, "rooms", ""},
		{`{"rooms":123456789012345678}`, "rooms", "123456789012345678"},
		{`{"rooms":1234567890123456789}`, "rooms", ""}, // 19 digits
		{`{"rooms":`, "rooms", ""},
	} {
		if got := number(c.json, c.key); got != c.want {
			t.Errorf("number(%q, %q) = %q, want %q", c.json, c.key, got, c.want)
		}
	}
	if plural("1", "room", "rooms") != "1 room" || plural("0", "room", "rooms") != "0 rooms" || plural("12", "room", "rooms") != "12 rooms" {
		t.Errorf("plural")
	}
}

func TestRealmLink(t *testing.T) {
	if got := realmLink("gno.land/r/nym-warren001/stewards/v1"); got != "[`r/nym-warren001/stewards/v1`](/r/nym-warren001/stewards/v1)" {
		t.Errorf("realmLink = %q", got)
	}
	if got := realmLink("gno.land/r/a_b/c-d.e/v2"); got != "[`r/a_b/c-d.e/v2`](/r/a_b/c-d.e/v2)" {
		t.Errorf("realmLink = %q", got)
	}
	for _, bad := range []string{
		"", "gno.land/r/", "gno.land/p/nym-warren001/kit/v1", "gno.land/r/Upper/v1", "gno.land/r/a b",
		"gno.land/r/x](javascript:alert(1))", "gno.land/r/x`y", "gno.land/r/x\\", "gno.land/r/x\ny", "gno.land/r/caf\u00e9",
		"evil.land/r/x", "gno.land/r/" + strings.Repeat("a", 250),
	} {
		if got := realmLink(bad); got != "" {
			t.Errorf("realmLink(%q) = %q, want nothing", bad, got)
		}
	}
}

// unpct decodes a percent-encoded string (the browser's side of svgURI).
func unpct(s string) string {
	out := []byte{}
	for i := 0; i < len(s); i++ {
		if s[i] == '%' && i+2 < len(s) {
			n, err := strconv.ParseUint(s[i+1:i+3], 16, 8)
			if err == nil {
				out = append(out, byte(n))
				i += 2
				continue
			}
		}
		out = append(out, s[i])
	}
	return string(out)
}

// The world's own test of svgURI (world/v1, render_test.gno), on this copy.
func TestSvgURI(t *testing.T) {
	const prefix = "data:image/svg+xml;charset=utf-8,"
	long := strings.Repeat(`<path fill="#14101a" d="M0 0h1"/>`, 40)
	for _, svg := range []string{
		"",
		"<svg/>",
		`<svg width="100%"><rect fill="#abc"/></svg>`,
		"#",
		"%",
		"##%%#",
		`<text>%41 is not A, &#39; is</text>`,
		"<title>Caf\u00e9 \u65e5\u672c \u202e</title>#x",
		"a\nb\tc #",
		long,
		long + "\u00e9#" + long,
	} {
		got := svgURI(svg)
		if !strings.HasPrefix(got, prefix) {
			t.Fatalf("svgURI(%q) = %q", svg, got)
		}
		body := got[len(prefix):]
		for _, bad := range []string{"#", " ", "(", ")", "<", ">", "\"", "\n", "\\"} {
			if strings.Contains(body, bad) {
				t.Errorf("svgURI(%q) holds %q: %q", svg, bad, body)
			}
		}
		if dec := unpct(body); dec != svg {
			t.Errorf("svgURI(%q) decodes to %q", svg, dec)
		}
	}
}

// mustHave fails the test unless page holds every one of want.
func mustHave(t *testing.T, what, page string, want ...string) {
	t.Helper()
	for _, s := range want {
		if !strings.Contains(page, s) {
			t.Errorf("%s lacks %q", what, s)
		}
	}
}

// mustLack fails the test if page holds any of bad.
func mustLack(t *testing.T, what, page string, bad ...string) {
	t.Helper()
	for _, s := range bad {
		if strings.Contains(page, s) {
			t.Errorf("%s holds %q", what, s)
		}
	}
}

// scenes returns a reader of the spawn's picture that counts its calls.
func scenes(svg string, calls *int) func() string {
	return func() string {
		*calls++
		return svg
	}
}

// The page as the launched world would give it, from fixed reads.
func TestPage(t *testing.T) {
	calls := 0
	p := page(wjLaunched, roomCommons, "<svg>map</svg>", scenes("<svg>room</svg>", &calls))
	if !strings.HasPrefix(p, "# Warren\n\nWarren is a shared world of rooms in text and pixel art, built so that strangers can add rooms to it. ") {
		t.Fatalf("page opens with:\n%s", p[:120])
	}
	mustHave(t, "launched page", p,
		"calls, as the room's own realm, when a player there types a command that the world leaves to the room. ",
		"## Play\n\n- [Walk in as a ghost](/r/nym-warren001/world/v1:ghost/commons): see the room newcomers arrive in, ",
		"- [The world's page](/r/nym-warren001/world/v1): ",
		"![The map around the room newcomers arrive in, as it is now]("+svgURI("<svg>map</svg>")+")\n\n*The map around ",
		"At block 1842396 the world holds 6 rooms, 1 player and 0 items.\n\n## The packages Warren launched with\n\n",
		"[r/nym-warren001](/r/nym-warren001/) and [p/nym-warren001](/p/nym-warren001/)",
		"[the world's list of rooms](/r/nym-warren001/world/v1:rooms)",
		"- [r/nym-warren001/world/v1](/r/nym-warren001/world/v1$source): ",
		"- [p/nym-warren001/kittest/v1](/p/nym-warren001/kittest/v1$source): ",
		"the Portal Hall, a room from which ",
		"so that the room cannot call back into the world to change anything.",
		"assert the exact outcome.",
		"belong to [`r/nym-warren001/stewards/v1`](/r/nym-warren001/stewards/v1). ",
		"[REVIEW.md](https://github.com/OoJae/warren/blob/HEAD/REVIEW.md)",
		"## For agents\n\n",
		"`gnokey query vm/qeval -remote <rpc> -data '<expression>'`",
		"`gno.land/r/nym-warren001/world/v1.WorldJSON()`",
		"`gno.land/r/nym-warren001/world/v1.RoomJSON(\"commons\")`",
		"`gno.land/r/nym-warren001/world/v1.PlayerJSON(\"name\")`",
	)
	mustLack(t, "launched page", p, "has moved", "![The room", "rather than here", "every room is a realm", "whenever", "exact refusal")
	// The map fits, so the spawn's picture is not even read.
	if calls != 0 {
		t.Errorf("SceneSVG read %d times though the map fits", calls)
	}
	// Play, then the map, then the live line, then the packages.
	if i, j, k, l := strings.Index(p, "## Play"), strings.Index(p, "![The map"), strings.Index(p, "At block"), strings.Index(p, "## The packages"); !(i < j && j < k && k < l) {
		t.Errorf("order: play %d, map %d, live line %d, packages %d", i, j, k, l)
	}
	// Thirteen launch packages and this one, each linked to its source.
	if n := strings.Count(p, "$source): "); n != 14 {
		t.Errorf("%d package lines, want 14", n)
	}

	// Before a policy realm, and after a successor took over.
	wj := strings.Replace(wjLaunched, `"policy":"gno.land/r/nym-warren001/stewards/v1"`, `"policy":""`, 1)
	wj = strings.Replace(wj, `"successor":""`, `"successor":"gno.land/r/nym-warren001/world/v2"`, 1)
	p = page(wj, roomCommons, "<svg/>", scenes("<svg/>", &calls))
	mustHave(t, "moved page", p,
		"> [!NOTE] This world has moved\n> Play on in [`r/nym-warren001/world/v2`](/r/nym-warren001/world/v2). ",
		"belong to the world's admin key, until a policy realm accepts governance. ",
	)
}

// No figure on the page is kept by hand: once the package paths and the
// picture are taken out, every digit left is one the world's JSON gave.
// Both pictures are tried: the map, and the spawn's picture that stands in
// for a map too large.
func TestNoHandKeptFigures(t *testing.T) {
	calls := 0
	for _, chart := range []string{"<svg>1</svg>", strings.Repeat("1", maxPage)} {
		p := page(wjLaunched, roomCommons, chart, scenes("<svg>0</svg>", &calls))
		live := "At block 1842396 the world holds 6 rooms, 1 player and 0 items.\n\n"
		if !strings.Contains(p, live) {
			t.Fatalf("the page lacks the live line")
		}
		if strings.Count(p, "](data:") != 1 {
			t.Fatalf("the page does not show one picture")
		}
		p = strings.Replace(p, live, "", 1)
		for _, cut := range []string{svgURI("<svg>0</svg>"), svgURI("<svg>1</svg>"), "nym-warren001", "v1", "v2"} {
			p = strings.ReplaceAll(p, cut, "")
		}
		for i := 0; i < len(p); i++ {
			if p[i] >= '0' && p[i] <= '9' {
				lo, hi := i-40, i+40
				if lo < 0 {
					lo = 0
				}
				if hi > len(p) {
					hi = len(p)
				}
				t.Errorf("a digit kept by hand: %q", p[lo:hi])
				break
			}
		}
	}
}

// Nothing the world's JSON holds reaches the page unless it has the shape
// of what it should be.
func TestPageHostileReads(t *testing.T) {
	wj := `{"spawn":"x","policy":"gno.land/r/x](javascript:alert(1))","successor":"gno.land/r/<b>x</b>",` +
		`"rooms":"6","players":1,"items":1,"height":1}`
	calls := 0
	for _, room := range []string{
		`{"path":"x","slug":"x)](javascript:alert(1)"}`,
		`{"path":"x","slug":"Commons"}`,
		`{"path":"x","slug":"-commons"}`,
		`{"path":"x","slug":"a\"b"}`,
		`{"path":"x","slug":""}`,
		`{"path":"x","slug":"` + strings.Repeat("a", 65) + `"}`,
		`{"path":"` + strings.Repeat("a", 400) + `","slug":"commons"}`, // beyond the head read
		"null",
		"",
	} {
		p := page(wj, room, "", scenes("", &calls))
		mustLack(t, "page for "+room, p, ":ghost/", "javascript", "<b>", "has moved", "At block", "data:")
		mustHave(t, "page for "+room, p,
			"## Play\n\n- [The world's page](/r/nym-warren001/world/v1): ",
			"belong to the world's admin key, until a policy realm accepts governance. ",
			"`gno.land/r/nym-warren001/world/v1.RoomJSON(\"threshold\")`",
		)
	}
}

// However large the pictures, the page shows one at most, the map if it
// fits and else the spawn's, and stays within maxPage.
func TestPageBound(t *testing.T) {
	small := `<svg><rect fill="#123456"/></svg>`
	for _, c := range []struct {
		name, chart, scene string
		want               string // "map", "room" or ""
	}{
		{"both small", small, small, "map"},
		// As at the launch, measured on a local chain: the map was 9,289
		// bytes as a data: URI and the Commons 20,766.
		{"as launched", strings.Repeat("y", 9250), strings.Repeat("x", 20700), "map"},
		{"map too big", strings.Repeat("y", 30000), strings.Repeat("x", 20700), "room"},
		{"both too big", strings.Repeat("y", 40000), strings.Repeat("x", 40000), ""},
		{"no map", "", small, "room"},
		{"neither", "", "", ""},
		// '#' and '%' triple when encoded: 9000 bytes of them become 27000.
		{"map too big once encoded", strings.Repeat("%", 9000), small, "room"},
		{"room too big once encoded", strings.Repeat("y", 30000), strings.Repeat("#", 9000), ""},
	} {
		calls := 0
		p := page(wjLaunched, roomCommons, c.chart, scenes(c.scene, &calls))
		if len(p) > maxPage {
			t.Errorf("%s: page is %d bytes", c.name, len(p))
		}
		got := ""
		if strings.Contains(p, "![The map") {
			got += "map"
		}
		if strings.Contains(p, "![The room") {
			got += "room"
		}
		pictures := 1
		if c.want == "" {
			pictures = 0
		}
		if got != c.want || strings.Count(p, "](data:") != pictures {
			t.Errorf("%s: shows %q in %d pictures, want %q", c.name, got, strings.Count(p, "](data:"), c.want)
		}
		if c.want == "map" && calls != 0 {
			t.Errorf("%s: SceneSVG read though the map fits", c.name)
		}
		mustHave(t, c.name, p, "## Play", "## The packages Warren launched with", "## For a reviewer", "## For agents")
	}

	// At the edge. An SVG of 'a' alone is not changed by encoding, so a
	// picture one byte larger makes the page one byte longer, and the
	// largest picture shown must fill the page to its last byte.
	for _, which := range []string{"map", "room"} {
		draw := func(n int) string {
			if which == "map" {
				return page(wjLaunched, roomCommons, strings.Repeat("a", n), func() string { return "" })
			}
			return page(wjLaunched, roomCommons, strings.Repeat("b", maxPage), func() string { return strings.Repeat("a", n) })
		}
		lo, hi := 1, maxPage // shown at lo, not at hi
		if !strings.Contains(draw(lo), "](data:") || strings.Contains(draw(hi), "](data:") {
			t.Fatalf("%s: the bounds of the search do not hold", which)
		}
		for hi-lo > 1 {
			m := (lo + hi) / 2
			if strings.Contains(draw(m), "](data:") {
				lo = m
			} else {
				hi = m
			}
		}
		if n := len(draw(lo)); n != maxPage {
			t.Errorf("%s: the largest shown (%d bytes of SVG) makes a page of %d bytes, want %d", which, lo, n, maxPage)
		}
		if n := len(draw(hi)); n > maxPage {
			t.Errorf("%s: %d bytes of SVG make a page of %d bytes", which, hi, n)
		}
	}
}

// When the map is too large, the spawn's picture stands in for it: read
// from the test world, it is the bytes the world's own page shows it with.
func TestSceneLive(t *testing.T) {
	wj := world.WorldJSON()
	spawn := field(wj, "spawn")
	svg := world.SceneSVG(spawn)
	if svg == "" {
		t.Fatalf("no picture of the spawn %q", spawn)
	}
	p := page(wj, world.RoomJSON(spawn), strings.Repeat("y", maxPage), func() string { return world.SceneSVG(spawn) })
	const open = "![The room newcomers arrive in, as it is now]("
	i := strings.Index(p, open)
	if i < 0 || strings.Count(p, "](data:") != 1 || len(p) > maxPage {
		t.Fatalf("the page of %d bytes does not show the spawn's picture alone", len(p))
	}
	uri := p[i+len(open):]
	uri = uri[:strings.IndexByte(uri, ')')]
	if unpct(uri[len("data:image/svg+xml;charset=utf-8,"):]) != svg {
		t.Errorf("the picture is not the spawn's SceneSVG")
	}
	if !strings.Contains(world.Render(""), "]("+uri+")") {
		t.Errorf("the spawn's picture is not encoded as on the world's page")
	}
}
