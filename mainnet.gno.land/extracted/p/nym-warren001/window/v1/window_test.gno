package window

import (
	"strings"
	"testing"
)

const prefix = "data:image/svg+xml;charset=utf-8,"

// unescape undoes percent-encoding, as a browser does to a data: URI.
func unescape(t *testing.T, s string) string {
	t.Helper()
	const hex = "0123456789ABCDEF"
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '%' {
			b.WriteByte(s[i])
			continue
		}
		if i+2 >= len(s) {
			t.Fatalf("a bare %% at %d", i)
		}
		hi, lo := strings.IndexByte(hex, s[i+1]), strings.IndexByte(hex, s[i+2])
		if hi < 0 || lo < 0 {
			t.Fatalf("bad escape %q at %d", s[i:i+3], i)
		}
		b.WriteByte(byte(hi<<4 | lo))
		i += 2
	}
	return b.String()
}

// What the world draws holds '#' in every colour, quotes, spaces and
// angle brackets, '%' in widths, and a title in another script.
var svgs = []string{
	`<svg xmlns="http://www.w3.org/2000/svg" width="100%" viewBox="0 0 192 128"><rect fill="#1d1a2b" width="192" height="128"/>` +
		`<text x="4" y="12" fill="#f2efe6">Café — 茶室 (#2)</text><title>a "quoted" &amp; 'single' [bracket] {brace} | pipe ^ caret ` + "`tick`" + `</title></svg>`,
	"",
	"#",
	"%%%",
	"é",
	strings.Repeat(`<rect fill="#ab12cd" x="1"/>`, 400), // 11 KB, many dirty bytes
	strings.Repeat("a", 5000) + "#" + strings.Repeat("b", 5000),
}

func TestURI(t *testing.T) {
	for i, svg := range svgs {
		u := URI(svg)
		if !strings.HasPrefix(u, prefix) {
			t.Fatalf("%d: no prefix: %.80s", i, u)
		}
		body := u[len(prefix):]
		// Nothing that would end the URI or break out of a Markdown link:
		// no '#', no space, no quote, no parenthesis, no angle bracket, no
		// backtick, no byte outside printable ASCII.
		for j := 0; j < len(body); j++ {
			c := body[j]
			if c <= ' ' || c >= 0x7f || strings.IndexByte("#\"'()<>`\\{}|^", c) >= 0 {
				t.Fatalf("%d: byte %q at %d: %.80s", i, c, j, body[j:])
			}
		}
		if got := unescape(t, body); got != svg {
			t.Errorf("%d: decodes to %.80q, want %.80q", i, got, svg)
		}
	}
}

func TestImage(t *testing.T) {
	svg := svgs[0]
	if got := Image("The Commons", ""); got != "" {
		t.Errorf("an empty picture: %q", got)
	}
	if got, want := Image("The Commons", svg), "![The Commons]("+URI(svg)+")"; got != want {
		t.Errorf("Image = %.80q", got)
	}
	for _, c := range []struct{ alt, want string }{
		{"", ""},
		{"The Commons, live", "The Commons, live"},
		{"a](javascript:alert(1))", `a\](javascript:alert(1))`},
		{"[x] \\ `code`", "\\[x\\] \\\\ \\`code\\`"},
		{"two\nlines\r\tand\x00nul", "two lines  and nul"},
		{"Café‮ ​moi", "Café moi"},
	} {
		if got := altText(c.alt); got != c.want {
			t.Errorf("altText(%q) = %q, want %q", c.alt, got, c.want)
		}
	}
}

func TestLink(t *testing.T) {
	svg := svgs[0]
	img := Image("The Commons", svg)
	for _, c := range []struct{ href, want string }{
		{"/r/nym-warren001/world/v1:ghost/commons", "[" + img + "](/r/nym-warren001/world/v1:ghost/commons)"},
		{"https://gno.land/r/nym-warren001/world/v1", "[" + img + "](https://gno.land/r/nym-warren001/world/v1)"},
		{"/r/x/y:a b)(c", "[" + img + "](/r/x/y:a%20b%29%28c)"},
		{"javascript:alert(1)", img},
		{"//elsewhere.example/x", img},
		{"http://plain.example", img},
		{"", img},
	} {
		if got := Link("The Commons", svg, c.href); got != c.want {
			t.Errorf("Link(%q) = %.120q", c.href, got)
		}
	}
	if got := Link("x", "", "/r/a"); got != "" {
		t.Errorf("a link to no picture: %q", got)
	}
}
