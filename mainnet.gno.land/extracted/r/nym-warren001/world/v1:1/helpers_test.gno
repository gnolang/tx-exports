package world

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nym-warren001/grammar/v1"
	"gno.land/p/nym-warren001/kit/v1"
)

// Unit tests of the world's pure helpers. Several of them are fast paths
// standing in for kit or grammar functions; those are checked against the
// originals on the same inputs.

func TestSlugOf(t *testing.T) {
	cases := []struct{ path, want string }{
		{"gno.land/r/alice/study/v1", "study"},
		{"gno.land/r/alice/study", "study"},
		{"gno.land/r/alice/Dusty_Study/v12", "dusty-study"},
		{"gno.land/r/alice/my.room/v1/v2", "my-room"},
		{"gno.land/r/alice/__x__/v1", "x"},
		{"gno.land/r/alice/a--b/v1", "a-b"},
		{"gno.land/r/alice/v1", "alice"},
		{"gno.land/r/alice/abcdefghijklmnopqrstuvwxyz0123/v1", "abcdefghijklmnopqrstuvwx"},
		{"gno.land/r/alice/abcdefghijklmnopqrstuvw_xyz/v1", "abcdefghijklmnopqrstuvw"}, // no dash at the end
		{"gno.land/r/alice/___/v1", "room"},
		{"gno.land/r/alice/v1x", "v1x"},
	}
	for _, c := range cases {
		if got := slugOf(c.path); got != c.want {
			t.Errorf("slugOf(%q) = %q, want %q", c.path, got, c.want)
		}
	}
}

// Every slug the world can give, collision suffixes included, must be a
// legal sub-path segment, or the room's tip jar could never be derived
// (chain.DerivePkgSubAddr and cur.Sub panic on an illegal one).
func TestJarPaths(t *testing.T) {
	segs := []string{
		"study", "Dusty_Study", "-x-", "__x__", "a", "A", "9", "a.b", "x-", "-", "_", ".", "é", "éa", "aé",
		"a--b", "a_.-b", "UPPER", "abcdefghijklmnopqrstuvw_xyz", "abcdefghijklmnopqrstuvwxyz0123", "v1x", "",
	}
	for _, seg := range segs {
		path := "gno.land/r/test/" + seg + "/v1"
		base := slugOf(path)
		for _, n := range []int{1, 2, 10} {
			// Take the slugs before base-n, so that slugOf has to go on
			// to it (what it gives instead is checked all the same).
			taken := []string{base}
			for k := 2; k < n; k++ {
				suffix := "-" + strconv.Itoa(k)
				b := base
				if len(b) > MaxSlug-len(suffix) {
					b = strings.TrimRight(b[:MaxSlug-len(suffix)], "-")
				}
				taken = append(taken, b+suffix)
			}
			s := base
			if n > 1 {
				for _, x := range taken {
					slugs.Set(x, "gno.land/r/test/taken")
				}
				s = slugOf(path)
				for _, x := range taken {
					slugs.Remove(x)
				}
			}
			if why := revive(func() { jar(&room{slug: s}) }); why != nil {
				t.Errorf("slug %q (from %q) is not a legal jar sub-path: %v", s, seg, why)
			}
			if len(s) > MaxSlug {
				t.Errorf("slug %q is longer than %d", s, MaxSlug)
			}
		}
	}
}

func TestJournalRing(t *testing.T) {
	// A governance entry first, then more building entries than the ring
	// holds: they cannot push it out.
	record(0, "Listed", []string{"room", "gno.land/r/x", "listed", "false"}, true)
	for i := 0; i < JournalSize+6; i++ {
		record(int64(i), "T"+strconv.Itoa(i), []string{"k", "v" + strconv.Itoa(i), "q", "\"x\""}, false)
	}
	j := JournalJSON()
	if n := strings.Count(j, `"type":"T`); n != JournalSize {
		t.Errorf("the journal holds %d building entries, want %d", n, JournalSize)
	}
	if !strings.HasPrefix(j, `[{"h":0,"type":"Listed","attrs":{"room":"gno.land/r/x","listed":"false"}}`) {
		t.Errorf("the governance entry was pushed out, or is out of order: %s", j[:120])
	}
	first := strconv.Itoa(built - JournalSize)
	last := strconv.Itoa(built - 1)
	if !strings.HasPrefix(j, `[{"h":`) || !strings.Contains(j, `"type":"T`+first+`","attrs":{"k":"v`+first+`","q":"\"x\""}}`) ||
		!strings.HasSuffix(j, `"type":"T`+last+`","attrs":{"k":"v`+last+`","q":"\"x\""}}]`) {
		t.Errorf("JournalJSON = %s", j)
	}
	if strings.Index(j, `"type":"T`+first+`"`) > strings.Index(j, `"type":"T`+last+`"`) {
		t.Errorf("the journal is not oldest first")
	}
	record(7, "Bare", nil, false)
	if j := JournalJSON(); !strings.HasSuffix(j, `{"h":7,"type":"Bare","attrs":{}}]`) {
		t.Errorf("an entry without attributes: %s", j[len(j)-60:])
	}
	// The two rings merge in the order the entries were written, whatever
	// their heights.
	record(5, "Spawn", []string{"room", "a"}, true)
	record(5, "Dig", []string{"from", "b"}, false)
	record(5, "Spawn", []string{"room", "c"}, true)
	if j := JournalJSON(); !strings.HasSuffix(j, `"type":"Spawn","attrs":{"room":"a"}},{"h":5,"type":"Dig","attrs":{"from":"b"}},{"h":5,"type":"Spawn","attrs":{"room":"c"}}]`) {
		t.Errorf("merged out of order: %s", j[len(j)-160:])
	}
	// The governance ring turns on its own.
	for i := 0; i < RulingsSize+1; i++ {
		record(9, "Policy", []string{"policy", "p" + strconv.Itoa(i)}, true)
	}
	j = JournalJSON()
	if n := strings.Count(j, `"type":"Policy"`); n != RulingsSize || strings.Contains(j, `"listed":"false"`) || strings.Count(j, `"type":"T`) != JournalSize-2 {
		t.Errorf("after the governance ring turned: %d policies\n%s", n, j)
	}
}

func TestUniqueSlug(t *testing.T) {
	if got := slugOf("gno.land/r/x/threshold"); got != "threshold-2" {
		t.Errorf("slugOf(threshold) = %q", got)
	}
	long := "abcdefghijklmnopqrstuvwx" // MaxSlug bytes
	slugs.Set(long, "gno.land/r/test/long")
	got := slugOf("gno.land/r/test/" + long + "yz/v1")
	slugs.Remove(long)
	if got != "abcdefghijklmnopqrstuv-2" || len(got) > MaxSlug {
		t.Errorf("slugOf(long) = %q", got)
	}
	if got := slugOf("gno.land/r/x/fresh"); got != "fresh" {
		t.Errorf("slugOf(fresh) = %q", got)
	}
	// The launch rooms' slugs are kept for their own paths, and for no
	// stranger's.
	if got := slugOf("gno.land/r/stranger/commons/v1"); got != "commons-2" {
		t.Errorf("a stranger's commons got %q", got)
	}
	if got := slugOf("gno.land/r/nym-warren001/rooms/commons/v1"); got != "commons" {
		t.Errorf("the launch commons got %q", got)
	}
	if got := slugOf("gno.land/r/nym-warren001/rooms/library/v2"); got != "library-2" {
		t.Errorf("another path of the launch namespace got %q", got)
	}
	if findRoom("commons") != nil {
		t.Errorf("a kept slug names a room before it registers")
	}
}

func TestNameProblem(t *testing.T) {
	good := []string{"bob", "alice_2", "a-b", "abcdefghijklmnop", "badminton", "wardrobe", "warrant", "mystew"}
	bad := []string{"", "ab", "Bob", "1bob", "_bob", "-bob", "bo b", "abcdefghijklmnopq", "bób", "admin", "warren", "ghost", "me",
		"stewards", "warden", "threshold", "moderator", "official", "commons", "portalhall",
		// the world's name or a government's word in front
		"admin2", "official-x", "system_bot", "wardens", "warrenteam", "warren-hq", "stewards2", "steward9"}
	for _, n := range good {
		if why := nameProblem(n); why != "" {
			t.Errorf("nameProblem(%q) = %q, want ok", n, why)
		}
	}
	for _, n := range bad {
		if nameProblem(n) == "" {
			t.Errorf("nameProblem(%q) = ok, want a problem", n)
		}
	}
}

func TestIsWordIsKits(t *testing.T) {
	words := []string{"", "a", "go", "pull", "9lives", "x-y", "x_y", "-x", "_x", "Go", "a b", "é", "abcdefghijklmnop", "abcdefghijklmnopq", "a.b"}
	for _, w := range words {
		for _, max := range []int{1, 16} {
			if got, want := isWord(w, max), kit.IsWord(w, max); got != want {
				t.Errorf("isWord(%q, %d) = %v, kit.IsWord = %v", w, max, got, want)
			}
		}
	}
}

func TestCleanIsKits(t *testing.T) {
	texts := []string{
		"", " ", "hello", "  hello  ", "a  b", "a\tb", "line\nbreak", "\x07bell",
		"\x1b[31mred\x1b[0m", "café", "\u202eevil", "zero\u200bwidth", "x\x7fy",
		strings.Repeat("y", 300), strings.Repeat("é", 200), "end ", "~tilde~", "quote\"s",
	}
	texts = append(texts, "a\u2028b", "fake\u2029== The Threshold ==", "\u2028edge\u2028")
	// Text for tidy, the fast path for clean text that is not plain ASCII:
	// what it must pass, and everything kit.Clean would change.
	tidyOK := []string{
		"café", "Lenses are ground at the tinker's. — the Astronomer", "“curly” ‘quotes’", "東京",
		"stars ★ and 🌙", "e\u0301", "a\u00a0b", "x\ufffdy", "100% sure", "%7f is not DEL", "ae\u2027b",
		strings.Repeat("é", 2) + "!",
	}
	texts = append(texts, tidyOK...)
	texts = append(texts,
		"\u00a0edge", "edge\u00a0", "\u3000wide", "wide\u3000", "\u2000quad", "c1\u0085nel", "c1\u0080x", "c1\u009fx",
		"bom\ufeff", "\ufeffbom", "bidi\u2066x", "bidi\u202ax", "zwj\u200dx", "tab\tafter é", "é\x01", "é\x7f",
		"bad\xffbyte", "trunc\xe2\x80", "over\xc0\xaflong", "surr\xed\xa0\x80", "%10 é", "%1Fé", "%C2%85é",
		"é\u2028", "é\u2029x", strings.Repeat("é", 3), "éé", "aé",
	)
	for _, s := range texts {
		for _, max := range []int{5, kit.MaxLineLen} {
			// clean is kit.Clean on one line: the line separators kit.Clean
			// keeps become spaces.
			one := strings.ReplaceAll(strings.ReplaceAll(s, "\u2028", " "), "\u2029", " ")
			if got, want := clean(s, max), kit.Clean(one, max); got != want {
				t.Errorf("clean(%q, %d) = %q, want %q", s, max, got, want)
			}
			if strings.Contains(clean(s, max), "\u2028") || strings.Contains(clean(s, max), "\u2029") {
				t.Errorf("clean(%q) keeps a line separator", s)
			}
			if wd.plain(s, max) && kit.Clean(s, max) != s {
				t.Errorf("plain(%q, %d) but kit.Clean changes it", s, max)
			}
			if tidy(s, max) && kit.Clean(one, max) != s {
				t.Errorf("tidy(%q, %d) but kit.Clean changes it", s, max)
			}
		}
	}
	for _, s := range tidyOK {
		if !tidy(s, kit.MaxLineLen) {
			t.Errorf("tidy(%q) = false: clean text takes the slow path", s)
		}
	}
	// Bounds: a multi-byte rune at the cap.
	if !tidy("éé", 4) || tidy("éé", 3) || tidy("aé", 2) {
		t.Errorf("tidy ignores max")
	}
}

func TestVisibleTitle(t *testing.T) {
	for _, s := range []string{"The Study", "7", "Café", "東京"} {
		if !visibleTitle(s) {
			t.Errorf("visibleTitle(%q) = false", s)
		}
	}
	for _, s := range []string{"", "...", "\u200b\u200b", "\u3000", "- -"} {
		if visibleTitle(s) {
			t.Errorf("visibleTitle(%q) = true", s)
		}
	}
}

// The noun hint must never hide an item that grammar.Mentions would match.
func TestNounOfNeverHides(t *testing.T) {
	type thing struct{ name, kind string }
	things := []thing{
		{"silver feather", "feather"}, {"gold coin", "coin"}, {"key", "key"},
		{"old map.", "map"}, {"Brass Key", "key"}, {"the", "thing"}, {"a", "a"},
		{"café crème", "drink"}, {"note!", "paper"}, {"a key", "key"}, {"lamp, brass", "lamp"},
	}
	commands := []string{
		"take feather", "take silver feather", "take the silver", "x gold", "take coin",
		"take gold coin", "take key", "take brass key", "take map", "take old map",
		"take brass", "take crème", "x drink", "take note", "take paper", "take the",
		"take a", "take lamp", "take brass lamp",
	}
	for _, c := range commands {
		args := grammar.Parse(c).Args
		for _, th := range things {
			hit := grammar.Mentions(args, th.name, th.kind)
			noun := nounOf(th.name)
			skipped := noun != "" && !hasS(args, noun) && !hasS(args, th.kind)
			if hit && skipped {
				t.Errorf("%q mentions %q but its hint %q skips it", c, th.name, noun)
			}
		}
	}
}

func TestReadNameIsGrammars(t *testing.T) {
	for _, name := range []string{
		"silver feather", "Silver Feather", "silver feather!", "The Silver Feather.", "the a", "the",
		"  old   map. ", "café Crème", "lamp, brass", "a key", "Mr. Pickles", "?!", "key　ring",
	} {
		want := strings.Join(grammar.Parse("x "+name).Args, " ")
		if got := readName(name); got != want {
			t.Errorf("readName(%q) = %q, grammar reads %q", name, got, want)
		}
	}
}

func TestPick(t *testing.T) {
	its := func(nk ...string) []item {
		var out []item
		for i := 0; i+1 < len(nk); i += 2 {
			out = append(out, item{serial: uint64(i/2 + 1), name: nk[i], kind: nk[i+1], noun: nounOf(nk[i])})
		}
		return out
	}
	cases := []struct {
		items      []item
		cmd        string
		at         int
		question   string
		hitsAtMost int
	}{
		// Lookalikes read the same: the first will do.
		{its("silver feather", "feather", "Silver Feather", "feather", "silver feather!", "feather"), "drop feather", 0, "", 3},
		// Same name, other kind: told apart by kind, chosen by kind.
		{its("silver feather", "feather", "silver feather", "quill"), "drop silver feather", -1,
			"Which do you mean: the silver feather (feather) or the silver feather (quill)?", 2},
		{its("silver feather", "feather", "silver feather", "quill"), "drop feather", 0, "", 2},
		{its("silver feather", "quill", "silver feather", "feather"), "drop feather", 1, "", 2},
		// A longer lookalike cannot hide the real one, nor the reverse.
		{its("old silver feather", "feather", "silver feather", "feather"), "drop silver feather", 1, "", 2},
		{its("silver feather", "feather", "old silver feather", "feather"), "drop old silver feather", 1, "", 2},
		// Every name crossed with every kind: name and kind together.
		{its("silver feather", "feather", "silver feather", "quill", "gold feather", "feather", "gold feather", "quill"),
			"drop silver feather feather", 0, "", 4},
		{its("silver feather", "feather", "silver feather", "quill", "gold feather", "feather", "gold feather", "quill"),
			"drop gold feather quill", 3, "", 4},
		// Different things of a kind: ask, in order.
		{its("red key", "key", "blue key", "key", "green key", "key"), "drop key", -1,
			"Which do you mean: the red key, the blue key or the green key?", 3},
		{its("red key", "key", "blue key", "key"), "drop my blue key", 1, "", 2},
	}
	for _, c := range cases {
		args := grammar.Parse(c.cmd).Args
		hits := wd.mentioned(args, c.items)
		if len(hits) == 0 || len(hits) > c.hitsAtMost {
			t.Errorf("%q: hits %v", c.cmd, hits)
			continue
		}
		at, q := pick(args, c.items, hits)
		if at != c.at || q != c.question {
			t.Errorf("%q: pick = %d %q, want %d %q", c.cmd, at, q, c.at, c.question)
		}
	}
}

// What others said is told, newest last, without the listener's own lines,
// and only from the entries it has not heard yet.
func TestHeard(t *testing.T) {
	r := &room{title: "Dusty Study", log: make([]string, 0, LogSize)}
	ann, bob := &player{name: "ann"}, &player{name: "bob", resident: &resident{kind: "llm"}}
	r.logLine(100, ann, logSay, "hi bob")
	r.logLine(100, bob, logSay, "hello")
	r.logLine(100, bob, logEmote, "waves")
	r.logLine(101, bob, logSolved, "")
	if got := strings.Join(r.heard(ann, 0, 200), "|"); got != "bob [AI] says: hello|bob [AI] waves.|bob [AI] solved Dusty Study." {
		t.Errorf("ann hears %q", got)
	}
	if got := strings.Join(r.heard(bob, 0, 200), "|"); got != "ann says: hi bob" {
		t.Errorf("bob hears %q", got)
	}
	if got := r.heard(ann, 3, 200); len(got) != 1 {
		t.Errorf("ann hears from 3: %v", got)
	}
	if got := r.heard(ann, 4, 200); len(got) != 0 {
		t.Errorf("ann hears past the end: %v", got)
	}
	// Old lines are not news; and at most maxHeard, the newest.
	if got := r.heard(ann, 0, 101+ActiveBlocks); len(got) != 1 {
		t.Errorf("ann hears old lines: %v", got)
	}
	for i := 0; i < LogSize+3; i++ {
		r.logLine(300, bob, logSay, "n"+strconv.Itoa(i))
	}
	got := r.heard(ann, 0, 300)
	if len(got) != maxHeard || got[maxHeard-1] != "bob [AI] says: n18" {
		t.Errorf("after the ring turned: %v", got)
	}
	// An echo is the room's: marked, under no name, and not told to the
	// player whose command made it (who saw the room's reply instead).
	r.logLine(301, bob, logEcho, "bob says: the wheel turns")
	if got := r.heard(ann, r.logs-1, 301); len(got) != 1 || got[0] != "» bob says: the wheel turns" {
		t.Errorf("ann hears the echo as %v", got)
	}
	if got := r.heard(bob, r.logs-1, 301); len(got) != 0 {
		t.Errorf("bob hears his own echo: %v", got)
	}
}

func TestValidAddr(t *testing.T) {
	good := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	if !validAddr(good) {
		t.Errorf("a lower-case address is refused")
	}
	for _, a := range []address{"", "g1bad", address(strings.ToUpper(string(good))), "G1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh"} {
		if validAddr(a) {
			t.Errorf("validAddr(%q) = true", a)
		}
	}
}

func TestJstr(t *testing.T) {
	cases := []struct{ in, want string }{
		{"", `""`},
		{"plain text", `"plain text"`},
		{`say "hi"`, `"say \"hi\""`},
		{`back\slash`, `"back\\slash"`},
		{"tab\there\nnl\x00\x1f", `"tab\u0009here\u000anl\u0000\u001f"`},
		{"café", "\"café\""},
		{"a\u2028b\u2029c", `"a\u2028b\u2029c"`},
		{"bad\xffbyte", `"bad\ufffdbyte"`},
		{"\x7f", "\"\x7f\""},
		{"</script>&amp;", `"\u003c/script\u003e\u0026amp;"`},
		{"a<b", `"a\u003cb"`},
	}
	for _, c := range cases {
		if got := jstr(c.in); got != c.want {
			t.Errorf("jstr(%q) = %s, want %s", c.in, got, c.want)
		}
	}
	if got := obj("a", jint(-3), "b", jbool(true), "c", jstrs([]string{"x", "y\""}), "d", arr(nil)); got != `{"a":-3,"b":true,"c":["x","y\""],"d":[]}` {
		t.Errorf("obj = %s", got)
	}
}

func TestHeightKey(t *testing.T) {
	prev := ""
	for _, h := range []int64{0, 1, 255, 256, 65535, 1 << 40, 1<<62 + 7} {
		k := wd.heightKey(h)
		if len(k) != 8 || heightOf(k) != h {
			t.Errorf("heightKey(%d) does not round-trip", h)
		}
		if k <= prev {
			t.Errorf("heightKey(%d) does not sort after the one before", h)
		}
		prev = k
	}
	if wd.heightKey(-5) != wd.heightKey(0) {
		t.Errorf("a negative height is not clamped")
	}
}

func TestProgress(t *testing.T) {
	p := &player{}
	a := p.addProg("gno.land/r/x/a")
	b := p.addProg("gno.land/r/x/ab")
	if p.progIndex("gno.land/r/x/a") != a || p.progIndex("gno.land/r/x/ab") != b || p.progIndex("gno.land/r/x") != -1 {
		t.Fatalf("progIndex confuses paths: %d %d", a, b)
	}
	p.cur = b
	if p.progIndex("gno.land/r/x/a") != a {
		t.Errorf("progIndex misses a record when p.cur points elsewhere")
	}
	p.setProg(a, 70000, 0)
	if p.visitsAt(a) != 70000 || (p.marksAt(a)&markSolved != 0) {
		t.Errorf("record a = %d %v", p.visitsAt(a), (p.marksAt(a)&markSolved != 0))
	}
	p.setProg(a, 1<<40, markSolved)
	if p.visitsAt(a) != 0x7fffffff || !(p.marksAt(a)&markSolved != 0) {
		t.Errorf("record a does not saturate: %d", p.visitsAt(a))
	}
	p.setProg(a, 3, p.marksAt(a))
	if p.visitsAt(a) != 3 || !(p.marksAt(a)&markSolved != 0) {
		t.Errorf("marks do not survive a visit: %d %v", p.visitsAt(a), (p.marksAt(a)&markSolved != 0))
	}
	if p.visitsAt(b) != 0 || (p.marksAt(b)&markSolved != 0) {
		t.Errorf("record b changed")
	}
	if p.flagsAt(b) != nil {
		t.Errorf("flags before any were set")
	}
	p.progFlags = [][]string{nil, {"k=v"}}
	if p.flagsAt(a) != nil || p.flagsAt(b)[0] != "k=v" || p.flagsAt(2) != nil || p.flagsAt(-1) != nil {
		t.Errorf("flagsAt misreads progFlags %v", p.progFlags)
	}
}

func TestMerge(t *testing.T) {
	kvs := []string{"a=1", "b=2"}
	got := merge(kvs, []string{"b=3", "c=4", "a=", "d="})
	if strings.Join(got, ";") != "b=3;c=4" {
		t.Errorf("merge = %v", got)
	}
	if strings.Join(kvs, ";") != "a=1;b=2" {
		t.Errorf("merge changed its input: %v", kvs)
	}
}

func TestPresence(t *testing.T) {
	r := &room{}
	ps := make([]*player, hereRing+3)
	for i := range ps {
		ps[i] = &player{name: "p" + string(rune('a'+i))}
	}
	ps[1].resident = &resident{kind: "llm"}
	r.arrive(ps[0], 100)
	r.arrive(ps[1], 101)
	r.arrive(ps[2], 102)
	labels, others, more := r.present(200, "pc", 8)
	if strings.Join(labels, ",") != "+pb,pa" || others != 0 || more {
		t.Errorf("present = %v %d %v", labels, others, more)
	}
	if got := wd.people(labels, 2, false); got != "pb [AI], pa and 2 others" {
		t.Errorf("people = %q", got)
	}
	if got := wd.people([]string{"x"}, 1, false); got != "x and 1 other" {
		t.Errorf("people = %q", got)
	}
	if got := wd.people([]string{"x"}, 3, true); got != "x and 3 or more others" {
		t.Errorf("people = %q", got)
	}
	// Arriving again moves a player to the newest end, once.
	r.arrive(ps[0], 150)
	labels, _, _ = r.present(150, "", 8)
	if strings.Join(labels, ",") != "pa,pc,+pb" {
		t.Errorf("after re-arrival = %v", labels)
	}
	// Players idle for ActiveBlocks drop out of a look.
	labels, _, _ = r.present(150+ActiveBlocks, "", 8)
	if strings.Join(labels, ",") != "pa" {
		t.Errorf("after idling = %v", labels)
	}
	r.depart(ps[1])
	if _, n, _ := r.present(150, "", 0); n != 2 {
		t.Errorf("depart left %d", n)
	}
	// The ring holds hereRing players; a full ring of active players is
	// reported as "more".
	for i, p := range ps {
		r.arrive(p, int64(300+i))
	}
	if len(r.here) != hereRing || cap(r.here) != hereRing {
		t.Errorf("ring len %d cap %d", len(r.here), cap(r.here))
	}
	labels, others, more = r.present(400, "", 8)
	if len(labels) != 8 || others != hereRing-8 || !more {
		t.Errorf("full ring: %d labels, %d others, more %v", len(labels), others, more)
	}
}

func TestPlace(t *testing.T) {
	from := &room{path: "gno.land/r/test/from", x: 50, y: 50, placed: true}
	cells.Set(cellKey(50, 50), from.path)
	east := &room{path: "gno.land/r/test/east"}
	place(from, "east", east)
	if !east.placed || east.x != 51 || east.y != 50 {
		t.Errorf("east at %d,%d", east.x, east.y)
	}
	// The cell east is taken: the first free cell in the ring around it,
	// read from its top-left corner.
	east2 := &room{path: "gno.land/r/test/east2"}
	place(from, "east", east2)
	if east2.x != 50 || east2.y != 49 {
		t.Errorf("east2 at %d,%d", east2.x, east2.y)
	}
	// Not a compass direction: rings around from itself.
	down := &room{path: "gno.land/r/test/down"}
	place(from, "down", down)
	if down.x != 49 || down.y != 49 {
		t.Errorf("down at %d,%d", down.x, down.y)
	}
	// A placed room stays put; an unplaced from places nothing.
	place(from, "west", east)
	if east.x != 51 {
		t.Errorf("a placed room moved")
	}
	lost := &room{path: "gno.land/r/test/lost"}
	place(&room{}, "east", lost)
	if lost.placed {
		t.Errorf("placed from an unplaced room")
	}
	// Each compass direction is one step that way; y grows southwards.
	for i, c := range []struct {
		dir    string
		dx, dy int
	}{
		{"north", 0, -1}, {"south", 0, 1}, {"east", 1, 0}, {"west", -1, 0},
		{"northeast", 1, -1}, {"northwest", -1, -1}, {"southeast", 1, 1}, {"southwest", -1, 1},
	} {
		f := &room{path: "gno.land/r/test/compass" + strconv.Itoa(i), x: 100 + 10*i, y: 100, placed: true}
		to := &room{path: "gno.land/r/test/step" + strconv.Itoa(i)}
		place(f, c.dir, to)
		if !to.placed || to.x != f.x+c.dx || to.y != f.y+c.dy {
			t.Errorf("%s of %d,%d is %d,%d", c.dir, f.x, f.y, to.x, to.y)
		}
	}
}

func TestSentence(t *testing.T) {
	cases := map[string]string{"waves": "waves.", "asks why?": "asks why?", "": ""}
	for in, want := range cases {
		if got := sentence(in); got != want {
			t.Errorf("sentence(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestSourceLine(cur realm, t *testing.T) {
	// gno test runs on chain id "dev": the path alone.
	tn := &turn{p: &player{name: "src"}, r: &room{path: "gno.land/r/x/y"}, cmd: grammar.Cmd{Verb: "@source"}}
	tn.dispatch(cur)
	if got := wd.join(tn.out, "\n"); got != "This room is gno.land/r/x/y — read its code at gno.land/r/x/y$source" {
		t.Errorf("@source = %q", got)
	}
}

func TestIndex(t *testing.T) {
	before := nplayer
	var ps []*player
	for _, n := range []string{"bob", "bob_x", "bo-b", "zed", "alice", "bob-"} {
		p := &player{addr: address("g1test" + n + "xxxxxxxxxxxxxxxxxxxxxxxxxxxxx"), name: n}
		addPlayer(p)
		ps = append(ps, p)
	}
	for _, p := range ps {
		if wd.playerOf(p.addr) != p || playerNamed(p.name) != p {
			t.Errorf("%s is not found", p.name)
		}
	}
	if playerNamed("bo") != nil || playerNamed("bob_") != nil || wd.playerOf("g1nobody") != nil {
		t.Errorf("found a player who never joined")
	}
	removePlayer(ps[0])
	if wd.playerOf(ps[0].addr) != nil || playerNamed("bob") != nil || playerNamed("bob_x") != ps[1] {
		t.Errorf("removePlayer took the wrong entries")
	}
	for _, p := range ps[1:] {
		removePlayer(p)
	}
	if nplayer != before {
		t.Errorf("nplayer %d, want %d", nplayer, before)
	}
	for s := 0; s < shelves; s++ {
		checkShelf(t, "address shelf "+strconv.Itoa(s), rootOf(t, s, true), true)
		checkShelf(t, "name shelf "+strconv.Itoa(s), rootOf(t, s, false), false)
	}
}

// tnode is a node of a shelf's tree as the tests see it (world.gno keeps
// nodes as []any pairs).
type tnode struct {
	keys    []string
	kids    []*tnode
	players []*player
}

// rootOf is shelf s's root, by address or by name, as a tnode tree; a
// node whose below is of the wrong kind fails the test.
func rootOf(t *testing.T, s int, byAddress bool) *tnode {
	t.Helper()
	var view func(keys []string, below any) *tnode
	view = func(keys []string, below any) *tnode {
		n := &tnode{keys: keys}
		switch b := below.(type) {
		case []any:
			for _, k := range b {
				kn := k.([]any)
				if len(kn) != 2 {
					t.Fatalf("shelf %d: a node of %d slots", s, len(kn))
				}
				n.kids = append(n.kids, view(kn[0].([]string), kn[1]))
			}
		case []*player:
			if !byAddress {
				t.Fatalf("shelf %d: players in a name tree", s)
			}
			n.players = b
		case nil:
			if byAddress {
				t.Fatalf("shelf %d: an address leaf without players", s)
			}
		default:
			t.Fatalf("shelf %d: a node over %T", s, below)
		}
		return n
	}
	if byAddress {
		if len(addrPlayers[s]) != len(addrKeys[s]) {
			if addrPlayers[s] != nil {
				t.Fatalf("shelf %d: a root with kids keeps players", s)
			}
			return view(addrKeys[s], counts.kids[s])
		}
		return view(addrKeys[s], addrPlayers[s])
	}
	if k := nameKeys[s]; len(k) > 0 && k[0][len(k[0])-1] == 0 {
		return view(nameKeys[s], counts.kids[shelves+s])
	}
	if counts.kids != nil && counts.kids[shelves+s] != nil {
		t.Fatalf("name shelf %d: a leaf root with kids", s)
	}
	return view(nameKeys[s], nil)
}

// checkShelf checks a shelf's tree: keys sorted and within their bounds,
// values in step with keys, no node over shelfCap, every leaf at one
// depth. It returns the depth and the number of entries.
func checkShelf(t *testing.T, what string, root *tnode, byAddress bool) (depth, entries int) {
	t.Helper()
	leafDepth := -1
	var walk func(n *tnode, lo, hi string, d int)
	walk = func(n *tnode, lo, hi string, d int) {
		if len(n.keys) > shelfCap {
			t.Errorf("%s: a node of %d keys", what, len(n.keys))
		}
		for i, k := range n.keys {
			if (i > 0 && n.keys[i-1] >= k) || (lo != "" && k < lo) || (hi != "" && k >= hi) {
				t.Errorf("%s: key %q out of order or bounds [%q, %q)", what, k, lo, hi)
			}
		}
		if len(n.kids) == 0 {
			if leafDepth < 0 {
				leafDepth = d
			} else if d != leafDepth {
				t.Errorf("%s: leaves at depths %d and %d", what, leafDepth, d)
			}
			if (byAddress && len(n.players) != len(n.keys)) || (!byAddress && len(n.players) != 0) {
				t.Errorf("%s: a leaf's values are out of step with its keys", what)
			}
			for i, k := range n.keys {
				if byAddress && string(n.players[i].addr) != k {
					t.Errorf("%s: %q files the player at %s", what, k, n.players[i].addr)
				}
				if name, addr, ok := strings.Cut(k, "\x00"); !byAddress && (!ok || name == "" || len(addr) < 20) {
					t.Errorf("%s: entry %q is not a name, a zero byte and an address", what, k)
				}
			}
			entries += len(n.keys)
			return
		}
		if len(n.kids) != len(n.keys)+1 || len(n.players) != 0 {
			t.Errorf("%s: an inner node with %d keys and %d kids", what, len(n.keys), len(n.kids))
			return
		}
		for _, k := range n.keys {
			if !byAddress && strings.IndexByte(k, 0) != len(k)-1 {
				t.Errorf("%s: bound %q is not a name and its zero byte", what, k)
			}
		}
		for i, k := range n.kids {
			l, h := lo, hi
			if i > 0 {
				l = n.keys[i-1]
			}
			if i < len(n.keys) {
				h = n.keys[i]
			}
			walk(k, l, h, d+1)
		}
	}
	walk(root, "", "", 1)
	return leafDepth, entries
}

// Shelf grinding (§9.7, Known costs): addresses ground to land on one
// shelf. However many there are, every node stays within shelfCap, so a
// lookup loads one bounded node a level, and the levels grow with the
// logarithm of the entries; names, which choose their shelf outright, too.
// Leaving empties leaves without reshaping the tree.
func TestIndexGrinding(t *testing.T) {
	victim := &player{addr: address("g1victimxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxzz"), name: "victim"}
	addPlayer(victim)
	s := wd.shelfOf(string(victim.addr))
	before := nplayer
	_, had := checkShelf(t, "before", rootOf(t, s, true), true)
	const n = 3000
	var ground []*player
	for i := 0; len(ground) < n; i++ {
		// Same first character, length and last two characters as the
		// victim's address: the same shelf, by address and by name.
		a := address("g1" + strconv.Itoa(1000000+i*7919%1000003) + strings.Repeat("q", 29) + "zz")
		a = a[:len(victim.addr)-2] + "zz"
		if wd.shelfOf(string(a)) != s || wd.playerOf(a) != nil {
			t.Fatalf("ground address %s is not on shelf %d", a, s)
		}
		name := "v" + strconv.Itoa(100000+i) + "victim"[4:]
		p := &player{addr: a, name: name}
		addPlayer(p)
		ground = append(ground, p)
	}
	depth, entries := checkShelf(t, "ground address shelf", rootOf(t, s, true), true)
	if entries != had+n || depth > 3 {
		t.Errorf("after %d ground accounts: depth %d, %d entries (had %d)", n, depth, entries, had)
	}
	if d, _ := checkShelf(t, "ground name shelf", rootOf(t, wd.shelfOf(ground[0].name), false), false); d > 3 {
		t.Errorf("name shelf depth %d", d)
	}
	if wd.playerOf(victim.addr) != victim || playerNamed("victim") != victim {
		t.Errorf("the victim is lost")
	}
	for i, p := range ground {
		if wd.playerOf(p.addr) != p || playerNamed(p.name) != p {
			t.Fatalf("ground player %d (%s) is lost", i, p.name)
		}
	}
	// The players page walks the name tree's leaves: a full page deep in
	// the ground shelf, and every name once over all the pages.
	const pageSize = 50 // Render's rows a directory page
	if out := Render("players?page=30"); strings.Count(out, "\n- **") != pageSize {
		t.Errorf("players page 30 has %d rows", strings.Count(out, "\n- **"))
	}
	listed := 0
	for pg := 1; pg <= nplayer/pageSize+1; pg++ {
		listed += strings.Count(Render("players?page="+strconv.Itoa(pg)), "\n- **")
	}
	if listed != nplayer {
		t.Errorf("the players pages list %d of %d players", listed, nplayer)
	}
	// Leaving, in an order that empties whole leaves, keeps the tree's
	// shape and every lookup right.
	for i := 0; i < n; i += 2 {
		removePlayer(ground[i])
	}
	for i := n - 1; i >= n/2; i -= 2 {
		removePlayer(ground[i])
	}
	d2, left := checkShelf(t, "after leaving", rootOf(t, s, true), true)
	if d2 != depth || left != entries-n/2-n/4 {
		t.Errorf("after leaving: depth %d (was %d), %d entries", d2, depth, left)
	}
	for i, p := range ground {
		gone := i%2 == 0 || (i >= n/2 && (n-1-i)%2 == 0)
		if (wd.playerOf(p.addr) == nil) != gone || (playerNamed(p.name) == nil) != gone {
			t.Fatalf("after leaving, ground player %d found=%v, want gone=%v", i, wd.playerOf(p.addr) != nil, gone)
		}
		if !gone {
			removePlayer(p)
		}
	}
	// A name given up can be taken again by another address, sorting
	// before the old one, while the old entry's name may stay as a bound.
	var again []*player
	for i := 0; i < n; i += 50 {
		p := &player{addr: address("g10" + strconv.Itoa(1000000+i) + strings.Repeat("r", 30)), name: ground[i].name}
		addPlayer(p)
		again = append(again, p)
	}
	for _, p := range again {
		if playerNamed(p.name) != p {
			t.Fatalf("%s, taken again, is lost", p.name)
		}
		removePlayer(p)
	}
	checkShelf(t, "ground name shelf, at the end", rootOf(t, wd.shelfOf(ground[0].name), false), false)
	removePlayer(victim)
	if nplayer != before-1 {
		t.Errorf("nplayer %d, want %d", nplayer, before-1)
	}
}

// The guess of unknownVerb: one edit out (a byte inserted, deleted or
// replaced, or two neighbouring bytes swapped) from a built-in, then from
// a way out, which go takes; never two.
func TestUnknownVerb(t *testing.T) {
	tn := &turn{r: &room{exits: []string{"north", "trapdoor"}}}
	for _, c := range []struct{ in, want string }{
		{"lok", "look"},
		{"loook", "look"},
		{"hlep", "help"},
		{"exmaine", "examine"},
		{"invetory", "inventory"},
		{"og", "go"},
		{"hme", "home"}, // home comes before help, which is two out
		{"nroth", "go north"},
		{"trapdoor", "go trapdoor"}, // a way out that is not a direction
		{"trapdor", "go trapdoor"},
		{"dance", ""},
		{"inevntroy", ""}, // two swaps
		{"lk", ""},
		{"xyzzy", ""},
		{"lookinginthemirrorforalongtimenow", ""},
		{"lööк", ""},
	} {
		want := `"` + c.in + `" is not a command here. Type help to see what you can do.`
		if c.want != "" {
			want = `"` + c.in + `" is not a command here. Did you mean ` + c.want + "?"
		}
		if got := unknownVerb(tn, c.in); got != want {
			t.Errorf("%s: %q", c.in, got)
		}
	}
	if got := unknownVerb(tn, "@exts"); got != "Unknown command @exts. Did you mean @exits?" {
		t.Errorf("@exts: %q", got)
	}
	if got := unknownVerb(tn, "@sauce"); got != "Unknown command @sauce. Try help." {
		t.Errorf("@sauce: %q", got)
	}
	// Against the full edit table (optimal string alignment), on every
	// pair of words of up to four bytes from a three-letter alphabet, none
	// of them near a built-in.
	words := []string{""}
	for n := 0; n < 4; n++ {
		for _, w := range words {
			if len(w) == n {
				words = append(words, w+"a", w+"b", w+"c")
			}
		}
	}
	for _, a := range words[1:] {
		for _, b := range words[1:] {
			tn.r.exits = []string{b}
			near := strings.HasSuffix(unknownVerb(tn, a), " Did you mean go "+b+"?")
			if d := osa(a, b); near != (d <= 1) {
				t.Fatalf("%q and %q are %d apart, but near is %v", a, b, d, near)
			}
		}
	}
}

// osa is the distance between a and b by the full table.
func osa(a, b string) int {
	d := make([][]int, len(a)+1)
	for i := range d {
		d[i] = make([]int, len(b)+1)
		d[i][0] = i
	}
	for j := range d[0] {
		d[0][j] = j
	}
	for i := 1; i <= len(a); i++ {
		for j := 1; j <= len(b); j++ {
			c := d[i-1][j-1]
			if a[i-1] != b[j-1] {
				c++
			}
			if d[i-1][j]+1 < c {
				c = d[i-1][j] + 1
			}
			if d[i][j-1]+1 < c {
				c = d[i][j-1] + 1
			}
			if i > 1 && j > 1 && a[i-1] == b[j-2] && a[i-2] == b[j-1] && d[i-2][j-2]+1 < c {
				c = d[i-2][j-2] + 1
			}
			d[i][j] = c
		}
	}
	return d[len(a)][len(b)]
}
