package world

import (
	"strconv"
	"strings"
	"testing"
)

// Unit tests of render.gno's functions: escaping, the data: URI encoder
// and the formatters. Pages, and the helpers that are closures in Render,
// are tested from outside in render_pages_test.gno.

func TestEsc(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"", ""},
		{"The Threshold", "The Threshold"},
		{"Dusty Study, a nook; quiet? yes: 'very' \"so\" 50% a/b x=y a-b c.d", "Dusty Study, a nook; quiet? yes: 'very' \"so\" 50% a/b x=y a-b c.d"},
		// A leading digit or marker could open a list or a heading.
		{"1. first", `1\. first`},
		{"- item", `\- item`},
		{"# Big", `\# Big`},
		{"> quote", `\> quote`},
		{"[x](javascript:alert(1))", `\[x\]\(javascript:alert\(1\)\)`},
		{"![img](data:x)", `\!\[img\]\(data:x\)`},
		{"<script>alert(1)</script>", `\<script\>alert\(1\)\</script\>`},
		{"a & b &amp; c", `a \& b \&amp; c`},
		{"**bold** _it_ ~~s~~ `code`", "\\*\\*bold\\*\\* \\_it\\_ \\~\\~s\\~\\~ \\`code\\`"},
		{"pay $5 and $6", `pay \$5 and \$6`},
		{"hi @alice", `hi \@alice`},
		{"a | b", `a \| b`},
		{`back\slash $x`, `back\\slash \$x`},
		{"<gno-button href=\"/x\" label=\"y\" />", `\<gno\-button href="/x" label="y" /\>`},
		{"</gno-foreign>", `\</gno\-foreign\>`},
		// Bidi and zero-width characters are dropped; controls and line separators become spaces.
		{"evil\u202egnp.exe", "evilgnp\\.exe"},
		{"a\u2028b\u2029c", "a b c"},
		{"zero\u200bwidth\u2060joiner\u061c\ufeff", "zerowidthjoiner"},
		{"tab\there\nnew", "tab here new"},
		{"café $1", `café \$1`},
		{"日本語 [x]", `日本語 \[x\]`},
	} {
		if got := escape(c.in, false); got != c.want {
			t.Errorf("escape(%q, false) = %q, want %q", c.in, got, c.want)
		}
	}
}

func TestAttr(t *testing.T) {
	for _, c := range []struct{ in, want string }{
		{"east → Dusty Study", "east → Dusty Study"},
		{`a "quoted" <tag> & 'x'`, "a &quot;quoted&quot; &lt;tag&gt; &amp; &#39;x&#39;"},
		{"\" /><gno-button href=\"javascript:x\" label=\"", "&quot; /&gt;&lt;gno-button href=&quot;javascript:x&quot; label=&quot;"},
		{"rtl\u202eoverride\u2028line", "rtloverride line"},
		{"new\nline", "new line"},
	} {
		if got := escape(c.in, true); got != c.want {
			t.Errorf("escape(%q, true) = %q, want %q", c.in, got, c.want)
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
		"<title>Café 日本 \u202e</title>#x",
		"a\nb\tc #",
		long,
		long + "é#" + long,
	} {
		got := svgURI(svg)
		if !strings.HasPrefix(got, prefix) {
			t.Fatalf("svgURI(%q) = %q", svg, got)
		}
		body := got[len(prefix):]
		// Nothing that would end the URI, break out of a markdown link or
		// be decoded twice.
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

func TestItoa(t *testing.T) {
	for _, n := range []int64{0, 1, 9, 10, 42, 99, 100, 101, 999, 1000, 12345, 1234567, 999999999, 1 << 40, -1, -100} {
		if got, want := itoa(n), strconv.FormatInt(n, 10); got != want {
			t.Errorf("itoa(%d) = %q", n, got)
		}
	}
}

func TestJoinSplit(t *testing.T) {
	if got := wd.join([]string{"a", "b", "c"}, ", "); got != "a, b, c" {
		t.Errorf("join = %q", got)
	}
	if got := wd.join(nil, ", "); got != "" {
		t.Errorf("join nil = %q", got)
	}
	parts := splitSep("Dig" + sep + "from" + sep + "a" + sep + "dir" + sep + "east")
	if wd.join(parts, "|") != "Dig|from|a|dir|east" {
		t.Errorf("splitSep = %v", parts)
	}
}

// The room's own words (echoes) are shown apart from what players say, on
// the ghost page and the record, and an unlisted room's log is on neither.
func TestRenderNarration(t *testing.T) {
	r := &room{path: "gno.land/r/test/narrator/v1", slug: "narrator", title: "Narrator", listed: true, log: make([]string, 0, LogSize)}
	rooms.Set(r.path, r)
	slugs.Set(r.slug, r.path)
	ann := &player{name: "ann"}
	r.logLine(10, ann, logSay, "hello")
	r.logLine(11, ann, logEcho, "The wheel turns [x](javascript:y)")
	r.logLine(12, ann, logEmote, "waves")
	for _, page := range []string{"ghost/narrator", "room/narrator"} {
		out := Render(page)
		for _, want := range []string{
			"quoted lines marked » are the room's own words:",
			"<gno-foreign label=\"Room log\">",
			"**ann**: hello\n\n> » *The wheel turns \\[x\\]\\(javascript:y\\)*\n\n*ann waves*\n\n",
		} {
			if !strings.Contains(out, want) {
				t.Errorf("%s lacks %q:\n%s", page, want, out)
			}
		}
	}
	r.listed = false
	if out := Render("room/narrator"); strings.Contains(out, "Room log") || strings.Contains(out, "wheel") {
		t.Errorf("an unlisted room's record shows its log:\n%s", out)
	}
	r.listed = true
	r.log, r.logs = r.log[:0], 0
	if out := Render("room/narrator"); !strings.Contains(out, "### Lately\n\n*Silence. Nobody has spoken here yet.*") {
		t.Errorf("a silent room's record:\n%s", out)
	}
}
