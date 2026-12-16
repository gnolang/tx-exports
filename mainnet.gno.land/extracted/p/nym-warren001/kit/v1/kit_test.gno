package kit

import (
	"strings"
	"testing"
)

func ctx() Ctx {
	return Ctx{
		World: "gno.land/r/nym-warren001/world/v1",
		Room:  "gno.land/r/alice/rooms/study/v1",
		Verb:  "unlock",
		Args:  []string{"door", "with", "brass", "key"},
		Items: []ItemRef{{Serial: 7, Issuer: "gno.land/r/bob/forge/v1", Kind: "key", Name: "brass key"}},
		Held: []ItemRef{
			{Serial: 7, Issuer: "gno.land/r/bob/forge/v1", Kind: "key", Name: "brass key"},
			{Serial: 9, Issuer: "gno.land/r/carol/library/v1", Kind: "feather", Name: "silver feather"},
		},
		Flags: []string{"door=locked", "tries=2"},
		Scene: []string{"lever=down"},
		Exits: []string{"north", "down"},
	}
}

func TestCtxHelpers(t *testing.T) {
	c := ctx()
	if c.Arg(0) != "door" || c.Arg(9) != "" || c.Arg(-1) != "" {
		t.Fatal("Arg")
	}
	if c.Rest() != "door with brass key" {
		t.Fatal("Rest: " + c.Rest())
	}
	if !c.Is("unlock", "door", "key") || c.Is("unlock", "chest") || c.Is("open", "door") {
		t.Fatal("Is")
	}
	if !c.Mentions("chest", "key") || c.Mentions("chest") {
		t.Fatal("Mentions")
	}
	if c.Flag("door") != "locked" || c.Flag("nope") != "" || !c.HasFlag("tries") {
		t.Fatal("Flag")
	}
	if c.State("lever") != "down" || c.State("chest") != "" {
		t.Fatal("State")
	}
	if !c.HasExit("down") || c.HasExit("up") {
		t.Fatal("HasExit")
	}
	if !c.Has("gno.land/r/carol/library/v1", "feather") || !c.Has("", "key") || c.Has("gno.land/r/evil/v1", "feather") {
		t.Fatal("Has")
	}
	if it, ok := c.Named("key"); !ok || it.Serial != 7 {
		t.Fatal("Named")
	}
	if _, ok := c.Named("feather"); ok {
		t.Fatal("Named must only see items the command named")
	}
	if _, ok := c.NamedFrom("gno.land/r/evil/v1", "key"); ok {
		t.Fatal("NamedFrom issuer")
	}
}

func TestBuildersDoNotAlias(t *testing.T) {
	base := Say("a")
	r1 := base.Then("b")
	r2 := base.Then("c")
	if len(base.Lines) != 1 || r1.Lines[1] != "b" || r2.Lines[1] != "c" {
		t.Fatal("Then aliases its input")
	}
	g1 := base.Give("key", "brass key", "")
	g2 := g1.Give("coin", "coin", "")
	g3 := g1.Give("gem", "gem", "")
	if len(g1.Grants) != 1 || g2.Grants[1].Kind != "coin" || g3.Grants[1].Kind != "gem" {
		t.Fatal("Give aliases its input")
	}
	f1 := base.Set("a", "1")
	f2 := f1.Set("b", "2")
	f3 := f1.Clear("c")
	if len(f1.Flags) != 1 || f2.Flags[1] != "b=2" || f3.Flags[1] != "c=" {
		t.Fatal("Set/Clear aliases its input")
	}
	e1 := base.Echo("x")
	e2 := e1.Echo("y")
	e3 := e1.Echo("z")
	if len(base.Echoes) != 0 || len(e1.Echoes) != 1 || e2.Echoes[1] != "y" || e3.Echoes[1] != "z" || e2.Lines[0] != "a" {
		t.Fatal("Echo aliases its input")
	}
	s := base.Show("lever", "up").Go("down").Solve().Take(ItemRef{Serial: 7})
	if s.Scene[0] != "lever=up" || s.Move != "down" || !s.Solved || s.Takes[0] != 7 {
		t.Fatal("builders")
	}
}

func TestUnknown(t *testing.T) {
	if Unknown(Ctx{Verb: "dance"}).Lines[0] != "You can't dance here." {
		t.Fatal("Unknown")
	}
	if Unknown(Ctx{}).Lines[0] != "Nothing happens." {
		t.Fatal("Unknown empty")
	}
}

func TestValidateAccepts(t *testing.T) {
	c := ctx()
	r := Say("The lock clicks.").Echo("The lock clicks.", "Someone got in.").Take(c.Items[0]).Give("badge", "study badge", "Proof you got in.").
		Set("door", "open").Clear("tries").Show("door", "open").Go("north").Solve()
	if msg := Validate(r, c); msg != "" {
		t.Fatal(msg)
	}
	if msg := Validate(Reply{}, Ctx{}); msg != "" {
		t.Fatal("empty reply must be legal: " + msg)
	}
}

func TestValidateRejects(t *testing.T) {
	c := ctx()
	long := make([]string, MaxLines+1)
	cases := []struct {
		name string
		r    Reply
		want string
	}{
		{"lines", Reply{Lines: long}, "too many lines"},
		{"echoes", Say("a").Echo("b", "c", "d"), "too many echoes"},
		{"teleport", Say("whoosh").Go("throne-room"), "move through an exit"},
		{"grants", Say().Give("a", "a", "").Give("b", "b", "").Give("c", "c", "").Give("d", "d", ""), "too many grants"},
		{"kind", Say().Give("Key", "key", ""), "bad item kind"},
		{"kind-empty", Say().Give("", "key", ""), "bad item kind"},
		{"name-empty", Say().Give("key", "", ""), "bad item name"},
		{"name-newline", Say().Give("key", "a\nb", ""), "bad item name"},
		{"name-long", Say().Give("key", strings.Repeat("x", MaxItemName+1), ""), "bad item name"},
		{"note-bidi", Say().Give("key", "key", "a‮b"), "bad item note"},
		{"steal", Reply{Takes: []uint64{9}}, "did not name"},
		{"forged-ref", Say().Take(ItemRef{Serial: 1, Issuer: "gno.land/r/carol/library/v1", Kind: "feather"}), "did not name"},
		{"dup-take", Reply{Takes: []uint64{7, 7}}, "duplicate take"},
		{"takes", Reply{Takes: []uint64{7, 7, 7, 7}}, "too many takes"},
		{"flags", Say().Set("a", "1").Set("b", "1").Set("c", "1").Set("d", "1").Set("e", "1"), "too many flag changes"},
		{"flag-key", Reply{Flags: []string{"Bad=1"}}, "bad flag"},
		{"flag-noeq", Reply{Flags: []string{"key"}}, "bad flag"},
		{"flag-val", Reply{Flags: []string{"k=" + strings.Repeat("v", MaxFlagVal+1)}}, "bad flag"},
		{"scene", Say().Show("a", "b").Show("a", "b").Show("a", "b").Show("a", "b").Show("a", "b"), "too many scene changes"},
		{"scene-syntax", Reply{Scene: []string{"lever=<script>"}}, "bad scene change"},
	}
	for _, tc := range cases {
		got := Validate(tc.r, c)
		if !strings.Contains(got, tc.want) {
			t.Errorf("%s: got %q, want %q", tc.name, got, tc.want)
		}
	}
}

func TestIsWord(t *testing.T) {
	for _, s := range []string{"a", "key", "door-2", "x_y", "9lives"} {
		if !IsWord(s, 16) {
			t.Errorf("IsWord(%q) = false", s)
		}
	}
	for _, s := range []string{"", "-a", "_a", "A", "a b", "a=b", "é", "seventeen-chars-x"} {
		if IsWord(s, 16) {
			t.Errorf("IsWord(%q) = true", s)
		}
	}
}

func TestClean(t *testing.T) {
	cases := [][3]string{
		{"  hi  ", "hi", ""},
		{"a\nb\tc\x00d", "abcd", ""},
		{"evil‮gnp.exe", "evilgnp.exe", ""},
		{"héllo", "hé", "3"},
		{"日本語", "日", "4"},
	}
	for _, c := range cases {
		max := 100
		if c[2] == "3" {
			max = 3
		} else if c[2] == "4" {
			max = 4
		}
		if got := Clean(c[0], max); got != c[1] {
			t.Errorf("Clean(%q, %d) = %q, want %q", c[0], max, got, c[1])
		}
	}
}

// slowClean is Clean without its fast path: the definition the fast path
// must agree with.
func slowClean(s string, max int) string {
	var b strings.Builder
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) ||
			(r >= 0x202a && r <= 0x202e) || (r >= 0x2066 && r <= 0x2069) || r == 0xfeff {
			continue
		}
		if b.Len()+len(string(r)) > max {
			break
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
}

func TestCleanFastPath(t *testing.T) {
	texts := []string{
		"", " ", "a", "hello", " hello", "hello ", "a  b", "~tilde~", "quote\"s", "line\nbreak", "\ttab", "x\x7fy",
		"café", "“curly” ‘quotes’ — dash", "東京", "stars ★ 🌙", "e\u0301", "a\u00a0b", "x\ufffdy", "100% sure",
		"\u00a0edge", "edge\u00a0", "\u3000wide", "wide\u3000", "\u2000quad", "\u1680ogham", "end\u205f",
		"c1\u0085nel", "c1\u0080x", "c1\u009fx", "bom\ufeff", "bidi\u2066x", "bidi\u202ex", "zwj\u200dx",
		"ls\u2028ps\u2029", "é\x01", "é\x7f", "bad\xffbyte", "trunc\xe2\x80", "over\xc0\xaf", "surr\xed\xa0\x80",
		strings.Repeat("y", 300), strings.Repeat("é", 200), "éé", "aé",
	}
	for _, s := range texts {
		for _, max := range []int{0, 1, 2, 3, 4, 5, 140, 1000} {
			if got, want := Clean(s, max), slowClean(s, max); got != want {
				t.Errorf("Clean(%q, %d) = %q, want %q", s, max, got, want)
			}
		}
	}
}

// TestCleanLong checks Clean against slowClean on pseudo-random text longer
// than max, where the fast path for a printable-ASCII prefix cuts it.
func TestCleanLong(t *testing.T) {
	pieces := []string{"a", "Z", "7", " ", " ", "~", "!", "\n", "\x00", "\x7f", "é", "\u202e", "\u2028", "日", "\xff", "\u00a0"}
	seed := uint32(1)
	next := func(n int) int {
		seed = seed*1664525 + 1013904223
		return int(seed>>16) % n
	}
	for i := 0; i < 400; i++ {
		b := ""
		ascii := next(2) == 0 // half the cases are printable ASCII up to the cut
		for n := next(48); n > 0; n-- {
			if ascii {
				b += pieces[next(6)]
			} else {
				b += pieces[next(len(pieces))]
			}
		}
		for _, max := range []int{1 + next(8), 1 + next(40), 280} {
			if got, want := Clean(b, max), slowClean(b, max); got != want {
				t.Errorf("Clean(%q, %d) = %q, want %q", b, max, got, want)
			}
		}
	}
	long := strings.Repeat("The logbook lies open. ", 13) // 299 bytes
	if got := Clean(long, MaxLineLen); got != strings.TrimSpace(long[:MaxLineLen]) {
		t.Errorf("Clean of a long line = %q", got)
	}
}

func TestQuoteRune(t *testing.T) {
	s := strings.Repeat("a", 63) + "é" + "tail" // é spans bytes 63 and 64
	if got, want := quote(s), "\""+strings.Repeat("a", 63)+"...\""; got != want {
		t.Errorf("quote cut a rune: %q, want %q", got, want)
	}
	if got := quote("short"); got != "\"short\"" {
		t.Errorf("quote(short) = %q", got)
	}
}

func TestIsWordNative(t *testing.T) {
	// The definition IsWord's native matcher must agree with.
	slow := func(s string, max int) bool {
		if len(s) == 0 || len(s) > max {
			return false
		}
		for i := 0; i < len(s); i++ {
			c := s[i]
			switch {
			case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
			case (c == '-' || c == '_') && i > 0:
			default:
				return false
			}
		}
		return true
	}
	for _, s := range []string{"", "a", "z9", "0", "a-b", "a_b", "-a", "_a", "a-", "A", "a b", "a=b", "é", "aé", "a\x00", "seventeen-chars-x", "{", "`", "/", ":"} {
		for _, max := range []int{0, 1, 3, 16} {
			if got, want := IsWord(s, max), slow(s, max); got != want {
				t.Errorf("IsWord(%q, %d) = %v, want %v", s, max, got, want)
			}
		}
	}
	for c := 0; c < 256; c++ {
		for _, s := range []string{string([]byte{byte(c)}), "a" + string([]byte{byte(c)})} {
			if got, want := IsWord(s, 4), slow(s, 4); got != want {
				t.Errorf("IsWord(%q) = %v, want %v", s, got, want)
			}
		}
	}
}
