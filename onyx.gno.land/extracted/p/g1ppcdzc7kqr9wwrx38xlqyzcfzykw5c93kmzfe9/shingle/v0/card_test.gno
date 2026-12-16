package shingle

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

// cur is a placeholder realm for uassert/urequire panic helpers; the
// callbacks below never cross, so a zero value is fine.
var cur realm

func newTestCard() *Card {
	return NewCard("Barkeep", "A tiny tavern menu.", "0.1.0", "gno.land/r/x/barkeep", "gnoland-1", "https://gw.example")
}

func readSkill() Skill {
	return Skill{
		ID: "menu", Name: "Menu", Description: "Show the menu.",
		Tags: []string{"tavern"}, Examples: []string{"What is on the menu?"},
		Kind: Read, Function: "Menu",
	}
}

func writeSkill() Skill {
	return Skill{
		ID: "order", Name: "Order", Description: "Order an item.",
		Kind: Write, Function: "Order", Params: []Param{{Name: "item", Type: "string"}},
	}
}

// ---- NewCard ----

func TestNewCardOK(t *testing.T) {
	c := newTestCard()
	uassert.Equal(t, "Barkeep", c.Name())
	uassert.Equal(t, "A tiny tavern menu.", c.Description())
	uassert.Equal(t, "0.1.0", c.Version())
	uassert.Equal(t, "gno.land/r/x/barkeep", c.RealmPath())
	uassert.Equal(t, "gnoland-1", c.ChainID())
	uassert.Equal(t, "https://gw.example", c.InterfaceURL())
	uassert.Equal(t, 0, len(c.Skills()))
}

// R1 #9: A2A needs a chain id and an absolute interface url.
func TestNewCardChainIDRequired(t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "shingle: card chain id is required", func() {
		NewCard("n", "d", "1", "gno.land/r/x/y", "", "https://gw")
	})
}

func TestNewCardInterfaceURL(t *testing.T) {
	for _, u := range []string{"", "gw.example", "ftp://gw", "javascript:alert(1)", "//gw", "HTTPS://gw"} {
		uassert.PanicsWithMessage(t, cur, "shingle: card interface url must start with https:// or http://", func() {
			NewCard("n", "d", "1", "gno.land/r/x/y", "dev", u)
		}, u)
	}
	c := NewCard("n", "d", "1", "gno.land/r/x/y", "dev", "http://localhost:8080//")
	uassert.Equal(t, "http://localhost:8080", c.InterfaceURL())
	uassert.True(t, strings.Contains(c.JSON(), `"url":"http://localhost:8080/a2a/gno.land/r/x/y"`))
}

// R1-fix2 #1: the interface url needs a host, no whitespace, max 200 bytes;
// only slashes after the host are trimmed.
func TestNewCardInterfaceURLHost(t *testing.T) {
	bad := map[string]string{
		"https://":                            "shingle: card interface url needs a host",
		"http://":                             "shingle: card interface url needs a host",
		"http:///":                            "shingle: card interface url needs a host",
		"https:///gw":                         "shingle: card interface url needs a host",
		"https://a b":                         "shingle: card interface url has whitespace",
		"https://gw\t/x":                      "shingle: card interface url has whitespace",
		"https://gw/\n":                       "shingle: card interface url has whitespace",
		"https://gw\u00a0":                    "shingle: card interface url has whitespace",
		" https://gw":                         "shingle: card interface url must start with https:// or http://",
		"https://" + strings.Repeat("a", 193): "shingle: card interface url longer than 200 bytes",
	}
	for u, msg := range bad {
		uassert.PanicsWithMessage(t, cur, msg, func() { NewCard("n", "d", "1", "gno.land/r/x/y", "dev", u) }, u)
	}
	ok := map[string]string{
		"https://gw":                          "https://gw",
		"https://gw/":                         "https://gw",
		"https://gw///":                       "https://gw",
		"https://gw/base/":                    "https://gw/base",
		"http://127.0.0.1:8080":               "http://127.0.0.1:8080",
		"https://" + strings.Repeat("a", 192): "https://" + strings.Repeat("a", 192),
	}
	for u, want := range ok {
		uassert.Equal(t, want, NewCard("n", "d", "1", "gno.land/r/x/y", "dev", u).InterfaceURL(), u)
	}
}

// R1-fix2 #1: chain id is at most 64 bytes of [a-z0-9-].
func TestNewCardChainIDFormat(t *testing.T) {
	for _, id := range []string{"dev", "onyx-1", "gnoland-1", strings.Repeat("a", 64)} {
		uassert.Equal(t, id, NewCard("n", "d", "1", "gno.land/r/x/y", id, "https://gw").ChainID())
	}
	const msg = "shingle: card chain id must match [a-z0-9-]+"
	for _, id := range []string{"Gnoland-1", "dev 1", "dev_1", "dev\n", "test.1", "\"x"} {
		uassert.PanicsWithMessage(t, cur, msg, func() { NewCard("n", "d", "1", "gno.land/r/x/y", id, "https://gw") }, id)
	}
	uassert.PanicsWithMessage(t, cur, "shingle: card chain id longer than 64 bytes", func() {
		NewCard("n", "d", "1", "gno.land/r/x/y", strings.Repeat("a", 65), "https://gw")
	})
}

func TestAddSkillDescriptionRequired(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.Description = ""
	uassert.PanicsWithMessage(t, cur, "shingle: skill description is required", func() { c.AddSkill(s) })
}

func TestNewCardEmptyName(t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "shingle: card name is required", func() {
		NewCard("", "d", "1", "gno.land/r/x/y", "dev", "https://gw")
	})
}

func TestNewCardEmptyDescription(t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "shingle: card description is required", func() {
		NewCard("n", "", "1", "gno.land/r/x/y", "dev", "https://gw")
	})
}

func TestNewCardEmptyVersion(t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "shingle: card version is required", func() {
		NewCard("n", "d", "", "gno.land/r/x/y", "dev", "https://gw")
	})
}

func TestNewCardEmptyRealmPath(t *testing.T) {
	uassert.PanicsWithMessage(t, cur, "shingle: card realm path is required", func() {
		NewCard("n", "d", "1", "", "dev", "https://gw")
	})
}

func TestNewCardDescriptionTooLong(t *testing.T) {
	uassert.NotPanics(t, cur, func() {
		NewCard("n", strings.Repeat("a", 500), "1", "gno.land/r/x/y", "dev", "https://gw")
	})
	uassert.PanicsWithMessage(t, cur, "shingle: card description longer than 500 bytes", func() {
		NewCard("n", strings.Repeat("a", 501), "1", "gno.land/r/x/y", "dev", "https://gw")
	})
}

// ---- AddSkill ----

func TestAddSkillEmptyID(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.ID = ""
	uassert.PanicsWithMessage(t, cur, "shingle: skill id is required", func() { c.AddSkill(s) })
}

func TestAddSkillDuplicateID(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	s := writeSkill()
	s.ID = "menu"
	uassert.PanicsWithMessage(t, cur, `shingle: duplicate skill id "menu"`, func() { c.AddSkill(s) })
}

func TestAddSkillEmptyName(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.Name = ""
	uassert.PanicsWithMessage(t, cur, "shingle: skill name required", func() { c.AddSkill(s) })
}

func TestAddSkillEmptyFunction(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.Function = ""
	uassert.PanicsWithMessage(t, cur, "shingle: skill function is required", func() { c.AddSkill(s) })
}

func TestAddSkillBadKind(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.Kind = ""
	uassert.PanicsWithMessage(t, cur, "shingle: skill kind must be read or write", func() { c.AddSkill(s) })
	s.Kind = Kind("admin")
	uassert.PanicsWithMessage(t, cur, "shingle: skill kind must be read or write", func() { c.AddSkill(s) })
}

func TestAddSkillDescriptionTooLong(t *testing.T) {
	c := newTestCard()
	s := readSkill()
	s.Description = strings.Repeat("a", 300)
	uassert.NotPanics(t, cur, func() { c.AddSkill(s) })
	s = writeSkill()
	s.Description = strings.Repeat("a", 301)
	uassert.PanicsWithMessage(t, cur, "shingle: skill description longer than 300 bytes", func() { c.AddSkill(s) })
}

func TestAddSkillMaxSkills(t *testing.T) {
	c := newTestCard()
	for i := 0; i < 32; i++ {
		s := readSkill()
		s.ID = "s" + strings.Repeat("x", i)
		c.AddSkill(s)
	}
	urequire.Equal(t, 32, len(c.Skills()))
	s := readSkill()
	s.ID = "one-too-many"
	uassert.PanicsWithMessage(t, cur, "shingle: card already has 32 skills", func() { c.AddSkill(s) })
}

func TestAddSkillTagsAppended(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	c.AddSkill(writeSkill())
	skills := c.Skills()
	uassert.Equal(t, "tavern,read,gno", strings.Join(skills[0].Tags, ","))
	uassert.Equal(t, "write,gno", strings.Join(skills[1].Tags, ","))
}

func TestAddSkillTagsNotDuplicated(t *testing.T) {
	c := newTestCard()
	s := writeSkill()
	s.Tags = []string{"gno", "write", "orders"}
	c.AddSkill(s)
	uassert.Equal(t, "gno,write,orders", strings.Join(c.Skills()[0].Tags, ","))
}

func TestAddSkillDoesNotAliasCallerSlices(t *testing.T) {
	c := newTestCard()
	tags := make([]string, 1, 8) // spare capacity would let append write into the caller's array
	tags[0] = "tavern"
	s := readSkill()
	s.Tags = tags
	c.AddSkill(s)
	tags[0] = "changed"
	uassert.Equal(t, "tavern", c.Skills()[0].Tags[0])
}

func TestSkillsReturnsCopy(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	got := c.Skills()
	got[0].Name = "Hacked"
	got[0].Tags[0] = "hacked"
	uassert.Equal(t, "Menu", c.Skills()[0].Name)
	uassert.Equal(t, "tavern", c.Skills()[0].Tags[0])
}

// ---- JSON ----

const goldenJSON = `{"name":"Barkeep","description":"A tiny tavern menu.","version":"0.1.0",` +
	`"supportedInterfaces":[{"url":"https://gw.example/a2a/gno.land/r/x/barkeep","protocolBinding":"JSONRPC","protocolVersion":"1.0"}],` +
	`"capabilities":{"streaming":false,"pushNotifications":false,"extensions":[{"uri":"https://github.com/safwaankira/shingle/ext/gno/v0",` +
	`"description":"Gno realm binding","required":false,"params":{"chainId":"gnoland-1","realmPath":"gno.land/r/x/barkeep",` +
	`"functions":[{"skill":"menu","function":"Menu","kind":"read","params":[]},` +
	`{"skill":"order","function":"Order","kind":"write","params":[{"name":"item","type":"string"}]}]}}]},` +
	`"defaultInputModes":["application/json","text/plain"],"defaultOutputModes":["application/json","text/markdown"],` +
	`"skills":[{"id":"menu","name":"Menu","description":"Show the menu.","tags":["tavern","read","gno"],"examples":["What is on the menu?"]},` +
	`{"id":"order","name":"Order","description":"Order an item.","tags":["write","gno"],"examples":[]}]}`

func TestJSONGolden(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	c.AddSkill(writeSkill())
	uassert.Equal(t, goldenJSON, c.JSON())
	// stable: same output twice
	uassert.Equal(t, c.JSON(), c.JSON())
}

// Required fields from a2a.proto (v1.0): AgentCard, AgentInterface,
// AgentCapabilities, AgentSkill.
func TestJSONHasRequiredA2AKeys(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	c.AddSkill(writeSkill())
	out := c.JSON()
	required := []string{
		// AgentCard
		`"name":`, `"description":`, `"supportedInterfaces":[`, `"version":`,
		`"capabilities":{`, `"defaultInputModes":[`, `"defaultOutputModes":[`, `"skills":[`,
		// AgentInterface
		`"url":`, `"protocolBinding":"JSONRPC"`, `"protocolVersion":"1.0"`,
		// AgentCapabilities + extension
		`"streaming":false`, `"pushNotifications":false`, `"extensions":[`, `"uri":`, `"required":false`, `"params":{`,
		// AgentSkill
		`"id":`, `"tags":[`,
	}
	for _, k := range required {
		uassert.True(t, strings.Contains(out, k), "missing "+k)
	}
	// removed in v1.0: top-level url / protocolVersion / preferredTransport
	uassert.False(t, strings.HasPrefix(out, `{"url"`))
	uassert.False(t, strings.Contains(out, `"preferredTransport"`))
}

func TestJSONNoSkills(t *testing.T) {
	c := newTestCard()
	out := c.JSON()
	uassert.True(t, strings.Contains(out, `"functions":[]`))
	uassert.True(t, strings.HasSuffix(out, `"skills":[]}`))
}

func TestJSONEscaping(t *testing.T) {
	desc := "Say \"hi\" \\ to | the\nbarkeep"
	c := NewCard("Bar \"Keep\"", desc, "1", "gno.land/r/x/y", "dev", "https://gw")
	s := writeSkill()
	s.Description = desc
	c.AddSkill(s)
	out := c.JSON()
	want := `"Say \"hi\" \\ to | the\nbarkeep"`
	uassert.True(t, strings.Contains(out, `"description":`+want+`,"version"`))
	uassert.True(t, strings.Contains(out, `"description":`+want+`,"tags"`))
	uassert.True(t, strings.Contains(out, `"name":"Bar \"Keep\""`))
	uassert.False(t, strings.Contains(out, "\n"))
}

func TestQuote(t *testing.T) {
	uassert.Equal(t, `""`, Quote(""))
	uassert.Equal(t, `"plain"`, Quote("plain"))
	uassert.Equal(t, `"a\"b"`, Quote(`a"b`))
	uassert.Equal(t, `"a\\b"`, Quote(`a\b`))
	uassert.Equal(t, `"\n\r\t"`, Quote("\n\r\t"))
	uassert.Equal(t, `"\u0000\u0001\u001f\u007f"`, Quote("\x00\x01\x1f\x7f"))
	uassert.Equal(t, `"a`+"\\u"+"2028"+"b"+"\\u"+"2029"+`c"`, Quote("a"+string(rune(0x2028))+"b"+string(rune(0x2029))+"c"))
	uassert.Equal(t, `"héllo ✓"`, Quote("héllo ✓"))
	uassert.Equal(t, "\"�\"", Quote("\xff"))
	uassert.Equal(t, `"</script>"`, Quote("</script>"))
	// a real U+FFFD passes through; mixed clean spans and escapes
	uassert.Equal(t, "\"a\uFFFDb\"", Quote("a\uFFFDb"))
	uassert.Equal(t, `"ab\"cd\\ef\u0001gh"`, Quote("ab\"cd\\ef\x01gh"))
	uassert.Equal(t, "\"x\uFFFDy\uFFFD\uFFFD\"", Quote("x\xc3y\xe2\x80"))
}

// The output must be pure ASCII for line separators: the bytes E2 80 A8/A9
// must never appear, whatever the input.
func TestQuoteNoRawLineSeparators(t *testing.T) {
	in := "x" + string(rune(0x2028)) + string(rune(0x2029)) + "y"
	out := Quote(in)
	uassert.Equal(t, 16, len(out), out)
	uassert.False(t, strings.Contains(out, string(rune(0x2028))))
	uassert.False(t, strings.Contains(out, string(rune(0x2029))))
	uassert.True(t, strings.Contains(out, "\\u"+"2028"+"\\u"+"2029"))
}

// ---- Sign ----

func TestSignLayout(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	c.AddSkill(writeSkill())
	out := c.Sign("VERIFIED")
	uassert.True(t, strings.HasPrefix(out, "# Barkeep\n\n**VERIFIED**\n\n> A tiny tavern menu\\.\n"), out)
	uassert.True(t, strings.Contains(out, "## Menu\n\n| Skill | Kind | Function |\n| --- | --- | --- |\n"), out)
	uassert.True(t, strings.Contains(out, "| Menu | read | Menu\\(\\) |\n"), out)
	uassert.True(t, strings.Contains(out, "| Order | write, you sign | Order\\(item string\\) |\n"), out)
}

// R1-fix2 #4: a write skill tagged "operator" is run by a service key, so
// the sign says "operator only", not "you sign".
func TestSignOperatorWriteSkill(t *testing.T) {
	c := newTestCard()
	w := writeSkill()
	w.Tags = []string{"operator"}
	c.AddSkill(w)
	r := readSkill()
	r.Tags = []string{"operator"}
	c.AddSkill(r)
	out := c.Sign("X")
	uassert.True(t, strings.Contains(out, "| Order | operator only | Order\\(item string\\) |\n"), out)
	uassert.True(t, strings.Contains(out, "| Menu | read | Menu\\(\\) |\n"), out)
	uassert.False(t, strings.Contains(out, "you sign"), out)
}

func TestSignWriteSkillsSayYouSign(t *testing.T) {
	c := newTestCard()
	c.AddSkill(readSkill())
	uassert.False(t, strings.Contains(c.Sign("X"), "you sign"))
	c.AddSkill(writeSkill())
	uassert.Equal(t, 1, strings.Count(c.Sign("X"), "you sign"))
}

func TestSignEscaping(t *testing.T) {
	desc := "Say \"hi\" \\ to | the\nbarkeep"
	c := NewCard("Evil [x](javascript:alert(1)) <b>", desc, "1", "gno.land/r/x/y", "dev", "https://gw")
	c.AddSkill(Skill{
		ID: "e", Name: "a|b\n| --- |", Description: desc, Kind: Write,
		Function: "F`x`", Params: []Param{{Name: "p|q", Type: "<s>"}},
	})
	out := c.Sign("BAD\n# badge")
	lines := strings.Split(out, "\n")

	// heading stays one line, link and html are neutralised
	uassert.True(t, strings.HasPrefix(lines[0], "# "))
	uassert.False(t, strings.Contains(out, "[x]("))
	uassert.False(t, strings.Contains(out, "<b>"))
	uassert.False(t, strings.Contains(out, "<s>"))
	// badge newline cannot start a new heading
	uassert.False(t, strings.Contains(out, "\n# badge"))
	// description newline stays inside the blockquote
	for _, l := range lines {
		uassert.False(t, l == "barkeep", "description escaped the blockquote")
	}
	// the only table rows are header, separator and one skill row
	rows := 0
	for _, l := range lines {
		if strings.HasPrefix(l, "|") {
			rows++
		}
	}
	uassert.Equal(t, 3, rows, out)
	// raw pipes inside the skill row are escaped: row has exactly 4 unescaped pipes
	row := lines[len(lines)-2]
	uassert.Equal(t, 4, strings.Count(row, "|")-strings.Count(row, `\|`), row)
	uassert.False(t, strings.Contains(row, "F`x`"), row)
}

// Every link, image, HTML and gnoweb action-link shape in any markdown field
// must render as plain text.
func TestSignNoLinksImagesOrHTML(t *testing.T) {
	attacks := []string{
		"[x](https://evil)",
		"![i](data:image/png;base64,AAAA)",
		"<b>bold</b>",
		"[Claim](/r/gnoland/wugnot$help&func=Transfer)",
		"<https://evil.example>",
	}
	for _, a := range attacks {
		desc := "line one\r\n" + a + "\rtail " + a
		c := NewCard("N "+a, desc, "1", "gno.land/r/x/y", "dev", "https://gw")
		c.AddSkill(Skill{
			ID: "e", Name: "S " + a, Description: a, Kind: Write,
			Function: "F" + a, Params: []Param{{Name: "p" + a, Type: "t" + a}},
		})
		out := c.Sign("B " + a)
		for _, bad := range []string{"](", "![", "<b>", "<https", "wugnot$"} {
			uassert.False(t, hasUnescaped(out, bad), a+" leaked "+bad+":\n"+out)
		}
		// every description line stays inside the blockquote
		uassert.True(t, strings.Contains(out, "> line one\n> "), out)
		uassert.True(t, strings.Contains(out, "\n> tail "), out)
		uassert.False(t, strings.Contains(out, "\r"), out)
	}
}

func TestSignDescriptionBlankLine(t *testing.T) {
	c := NewCard("N", "a\n\nb", "1", "gno.land/r/x/y", "dev", "https://gw")
	uassert.True(t, strings.Contains(c.Sign("X"), "> a\n>\n> b\n\n## Menu"), c.Sign("X"))
}

func TestSignNoSkills(t *testing.T) {
	c := newTestCard()
	uassert.Equal(t, "# Barkeep\n\n**V**\n\n> A tiny tavern menu\\.\n\n## Menu\n\n| Skill | Kind | Function |\n| --- | --- | --- |\n", c.Sign("V"))
}

// ---- caps ----

func TestNewCardCaps(t *testing.T) {
	ok := func(name, ver, path string) func() {
		return func() { NewCard(name, "d", ver, path, "dev", "https://gw") }
	}
	uassert.NotPanics(t, cur, ok(strings.Repeat("n", 100), strings.Repeat("v", 32), strings.Repeat("p", 200)))
	uassert.PanicsWithMessage(t, cur, "shingle: card name longer than 100 bytes", ok(strings.Repeat("n", 101), "1", "p"))
	uassert.PanicsWithMessage(t, cur, "shingle: card version longer than 32 bytes", ok("n", strings.Repeat("v", 33), "p"))
	uassert.PanicsWithMessage(t, cur, "shingle: card realm path longer than 200 bytes", ok("n", "1", strings.Repeat("p", 201)))
}

func TestAddSkillCaps(t *testing.T) {
	strs := func(n, size int) []string {
		out := make([]string, n)
		for i := range out {
			out[i] = strings.Repeat("x", size)
		}
		return out
	}
	params := func(n, size int) []Param {
		out := make([]Param, n)
		for i := range out {
			out[i] = Param{Name: strings.Repeat("n", size), Type: "string"}
		}
		return out
	}
	cases := []struct {
		msg  string
		edit func(s *Skill, over bool)
	}{
		{"shingle: skill id longer than 64 bytes", func(s *Skill, over bool) { s.ID = strings.Repeat("i", pick(over, 64)) }},
		{"shingle: skill name longer than 100 bytes", func(s *Skill, over bool) { s.Name = strings.Repeat("n", pick(over, 100)) }},
		{"shingle: skill function longer than 100 bytes", func(s *Skill, over bool) { s.Function = strings.Repeat("F", pick(over, 100)) }},
		{"shingle: more than 16 skill params", func(s *Skill, over bool) { s.Params = params(pick(over, 16), 1) }},
		{"shingle: param name longer than 64 bytes", func(s *Skill, over bool) { s.Params = params(1, pick(over, 64)) }},
		{"shingle: param type longer than 64 bytes", func(s *Skill, over bool) {
			s.Params = []Param{{Name: "p", Type: strings.Repeat("t", pick(over, 64))}}
		}},
		{"shingle: more than 16 skill tags", func(s *Skill, over bool) { s.Tags = strs(pick(over, 16), 1) }},
		{"shingle: skill tag longer than 32 bytes", func(s *Skill, over bool) { s.Tags = strs(1, pick(over, 32)) }},
		{"shingle: more than 8 skill examples", func(s *Skill, over bool) { s.Examples = strs(pick(over, 8), 1) }},
		{"shingle: skill example longer than 200 bytes", func(s *Skill, over bool) { s.Examples = strs(1, pick(over, 200)) }},
	}
	for _, tc := range cases {
		s := readSkill()
		tc.edit(&s, false)
		uassert.NotPanics(t, cur, func() { newTestCard().AddSkill(s) }, tc.msg)
		s = readSkill()
		tc.edit(&s, true)
		uassert.PanicsWithMessage(t, cur, tc.msg, func() { newTestCard().AddSkill(s) })
	}
}

// pick returns max, or max+1 when over is set.
func pick(over bool, max int) int {
	if over {
		return max + 1
	}
	return max
}

// hasUnescaped reports whether tok occurs in s without a backslash before it.
func hasUnescaped(s, tok string) bool {
	for i := 0; i+len(tok) <= len(s); i++ {
		if s[i:i+len(tok)] == tok && (i == 0 || s[i-1] != '\\') {
			return true
		}
	}
	return false
}
