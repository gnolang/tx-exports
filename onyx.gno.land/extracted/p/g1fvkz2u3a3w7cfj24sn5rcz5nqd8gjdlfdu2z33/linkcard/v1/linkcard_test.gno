package linkcard

import (
	"strings"
	"testing"
)

func TestCheckURL(t *testing.T) {
	good := []string{
		"https://example.com",
		"https://github.com/gnolang/gno?tab=readme",
		"http://example.org/a/b",
		"mailto:ada@example.com",
		"/r/gnoland/home",
		"/u/ada",
	}
	for _, u := range good {
		if ok, reason := CheckURL(u); !ok {
			t.Errorf("CheckURL(%q) refused: %s", u, reason)
		}
	}
	bad := []string{
		"",
		"javascript:alert(1)",
		"JavaScript:alert(1)",
		"data:text/html;base64,AAAA",
		"https://",
		"https://example.com/a b",
		"https://example.com/)[x](https://evil.com",
		"https://example.com\"onmouseover=x",
		"https://example.com/<script>",
		"mailto:nobody",
		"//evil.com",
		"ftp://example.com",
		"https://example.com/\nnext",
		"/r/" + strings.Repeat("a", MaxURLLen),
	}
	for _, u := range bad {
		if ok, _ := CheckURL(u); ok {
			t.Errorf("CheckURL(%q) accepted a link it should refuse", u)
		}
	}
}

func TestEscapeMarkdown(t *testing.T) {
	// Whatever goes in, nothing that markdown or gnoweb would act on may
	// come out unescaped, and the text must stay on one line.
	attacks := []string{
		"[click](https://x)",
		"![img](data:image/svg+xml;base64,AAAA)",
		"# heading",
		"<b>bold</b>",
		"<gno-form exec=\"Release\">",
		"line\nbreak\r\n> quote",
		"pipe | in table",
		"bare https://evil.example link",
		"rtl\u202Eevil\u200Bhidden",
	}
	for _, in := range attacks {
		got := EscapeMarkdown(in)
		if strings.ContainsAny(got, "\n\r") {
			t.Errorf("EscapeMarkdown(%q) = %q: contains a line break", in, got)
		}
		if strings.ContainsAny(got, "\u202E\u200B") {
			t.Errorf("EscapeMarkdown(%q) = %q: kept an invisible control", in, got)
		}
		for i := 0; i < len(got); i++ {
			if strings.IndexByte("[]()<>#!|:`*_", got[i]) >= 0 && (i == 0 || got[i-1] != '\\') {
				t.Errorf("EscapeMarkdown(%q) = %q: %q at %d is not escaped", in, got, got[i], i)
				break
			}
		}
	}
	if got := EscapeMarkdown("émoji 🍺 stays"); got != "émoji 🍺 stays" {
		t.Errorf("plain text changed: %q", got)
	}
}

func TestEscapeXML(t *testing.T) {
	got := EscapeXML(`<a href="x">Tom & 'Jerry'</a>`)
	want := "&lt;a href=&quot;x&quot;&gt;Tom &amp; &#39;Jerry&#39;&lt;/a&gt;"
	if got != want {
		t.Errorf("EscapeXML = %q, want %q", got, want)
	}
}

func TestTruncate(t *testing.T) {
	if got := Truncate("hello", 10); got != "hello" {
		t.Errorf("short string changed: %q", got)
	}
	if got := Truncate("hello world", 5); got != "hell…" {
		t.Errorf("Truncate = %q, want %q", got, "hell…")
	}
	if got := Truncate("🍺🍺🍺🍺", 3); got != "🍺🍺…" {
		t.Errorf("Truncate counts runes, got %q", got)
	}
	if got := Truncate("abc", 0); got != "" {
		t.Errorf("Truncate to 0 = %q", got)
	}
}

func TestFormatUgnot(t *testing.T) {
	cases := map[int64]string{
		0:          "0",
		1000000:    "1",
		1500000:    "1.5",
		42:         "0.000042",
		1234567890: "1234.56789",
		-2500000:   "-2.5",
	}
	for in, want := range cases {
		if got := FormatUgnot(in); got != want {
			t.Errorf("FormatUgnot(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestShortAddress(t *testing.T) {
	addr := "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	if got := ShortAddress(addr); got != "g1jg8m…sqf5" {
		t.Errorf("ShortAddress = %q", got)
	}
	if got := ShortAddress("g1short"); got != "g1short" {
		t.Errorf("short input changed: %q", got)
	}
}

func TestThemes(t *testing.T) {
	names := ThemeNames()
	if len(names) < 5 {
		t.Fatalf("expected at least 5 themes, got %d", len(names))
	}
	if names[0] != DefaultTheme().Name {
		t.Errorf("first theme should be the default")
	}
	seen := map[string]bool{}
	for _, n := range names {
		if seen[n] {
			t.Errorf("duplicate theme %q", n)
		}
		seen[n] = true
		if !HasTheme(n) || GetTheme(n).Name != n {
			t.Errorf("theme %q not found by name", n)
		}
	}
	if HasTheme("nope") {
		t.Errorf("unknown theme reported as present")
	}
	if GetTheme("nope").Name != DefaultTheme().Name {
		t.Errorf("unknown theme should fall back to the default")
	}
	// Themes returns a copy: changing it must not change the package.
	ts := Themes()
	ts[0].Name = "changed"
	if DefaultTheme().Name == "changed" {
		t.Errorf("Themes leaked internal state")
	}
}

func TestGnomeIsDeterministic(t *testing.T) {
	a1, a2 := GnomeSVG("ada", 64), GnomeSVG("ada", 64)
	if a1 != a2 {
		t.Fatalf("same seed gave different gnomes")
	}
	if GnomeSVG("ada", 64) == GnomeSVG("grace", 64) {
		t.Errorf("different seeds gave the same gnome")
	}
	if !strings.HasPrefix(a1, "<svg") || !strings.HasSuffix(a1, "</svg>") {
		t.Errorf("gnome is not a complete svg document")
	}
	// Traits stay in range for many seeds.
	for i := 0; i < 50; i++ {
		tr := Traits(strings.Repeat("x", i))
		if tr.Eyes < 0 || tr.Eyes > 3 || tr.Accessory < 0 || tr.Accessory > 3 || tr.Tilt < -12 || tr.Tilt > 12 {
			t.Errorf("traits out of range for seed %d: %+v", i, tr)
		}
	}
}

func TestCardEscapesUserText(t *testing.T) {
	svgDoc := CardSVG(Profile{
		Name: `<script>alert(1)</script>`, Handle: "ada",
		Bio: `"quoted" & <tagged>`, AvatarSeed: "ada", Theme: "neon",
	})
	if strings.Contains(svgDoc, "<script>") || strings.Contains(svgDoc, "<tagged>") {
		t.Errorf("card contains unescaped user markup")
	}
	if !strings.Contains(svgDoc, "&lt;script&gt;") {
		t.Errorf("card should show the escaped name")
	}
	md := Card(Profile{Name: "Ada", Handle: "ada"})
	if !strings.HasPrefix(md, "![Ada on Signpost](data:image/svg+xml;base64,") {
		t.Errorf("Card is not a markdown image: %.60s", md)
	}
}

func TestButton(t *testing.T) {
	md := Button("My blog", "https://example.com", "paper")
	if !strings.HasPrefix(md, "[![My blog](data:image/svg+xml;base64,") || !strings.HasSuffix(md, "](https://example.com)") {
		t.Errorf("unexpected button markdown: %.80s…", md)
	}
	defer func() {
		if r := recover(); r == nil {
			t.Errorf("Button accepted a javascript: link")
		}
	}()
	Button("x", "javascript:alert(1)", "paper")
}

func TestWrap(t *testing.T) {
	lines := wrap("one two three four five six seven", 9, 2)
	if len(lines) != 2 {
		t.Fatalf("want 2 lines, got %d: %v", len(lines), lines)
	}
	if lines[0] != "one two" {
		t.Errorf("line 1 = %q", lines[0])
	}
	if !strings.HasSuffix(lines[1], "…") {
		t.Errorf("cut text should end with an ellipsis, got %q", lines[1])
	}
	if got := wrap("", 10, 2); len(got) != 0 {
		t.Errorf("empty bio gave %v", got)
	}
	if got := wrap("short", 10, 2); len(got) != 1 || got[0] != "short" {
		t.Errorf("short bio gave %v", got)
	}
}
