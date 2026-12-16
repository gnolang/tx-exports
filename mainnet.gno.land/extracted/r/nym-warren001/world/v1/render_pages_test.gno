package world_test

import (
	"strings"
	"testing"

	"gno.land/p/nym-warren001/kit/v1"
	"gno.land/p/nym-warren001/kittest/v1"
	world "gno.land/r/nym-warren001/world/v1"
)

// Render's pages, from outside: what each route shows, that nothing a
// room or a player wrote can make markup, and that no path makes Render
// panic. The rooms and players here have names of their own so as not to
// disturb the other tests.

const hostile = "<script>alert(1)</script> [click](javascript:alert(1)) ![i](data:x) $x$ @admin | a | " +
	"</gno-foreign> <gno-button href=\"/evil\" label=\"y\" /> **b** \u202eevil\u2028line\u200bz"

// rawHas reports whether s holds sub not escaped by a backslash.
func rawHas(s, sub string) bool {
	for i := 0; ; {
		j := strings.Index(s[i:], sub)
		if j < 0 {
			return false
		}
		if i+j == 0 || s[i+j-1] != '\\' {
			return true
		}
		i += j + 1
	}
}

// unlabel drops the label="..." attributes of gnoweb tags, which gnoweb
// shows as plain text (attr has escaped their quotes).
func unlabel(s string) string {
	for {
		i := strings.Index(s, ` label="`)
		if i < 0 {
			return s
		}
		j := strings.Index(s[i+8:], `"`)
		if j < 0 {
			return s
		}
		s = s[:i] + s[i+8+j+1:]
	}
}

// checkPage fails the test if a page leaks markup or a forbidden rune.
func checkPage(t *testing.T, path, out string) {
	t.Helper()
	if len(out) > 1<<20 {
		t.Errorf("%q: %d bytes, over 1 MiB", path, len(out))
	}
	text := unlabel(out)
	for _, bad := range []string{"<script", "](javascript", "<gno-button href=\"/evil", "](data:x", "$x$"} {
		if rawHas(text, bad) {
			t.Errorf("%q: unescaped %q in:\n%s", path, bad, out)
		}
	}
	for _, r := range []string{"\u202e", "\u2028", "\u2029", "\u200b", "\x00"} {
		if strings.Contains(out, r) {
			t.Errorf("%q: holds %q", path, r)
		}
	}
	// gno-foreign blocks only ever close what they open.
	if strings.Count(out, "<gno-foreign") != strings.Count(out, "</gno-foreign>") {
		t.Errorf("%q: unbalanced gno-foreign:\n%s", path, out)
	}
}

func render(t *testing.T, path string) string {
	t.Helper()
	out := ""
	if why := panics(func() { out = world.Render(path) }); why != "" {
		t.Fatalf("Render(%q) panicked: %s", path, why)
	}
	if !strings.Contains(out, "\n# ") {
		t.Errorf("Render(%q) has no title:\n%s", path, out)
	}
	checkPage(t, path, out)
	return out
}

func wantAll(t *testing.T, path, out string, wants ...string) {
	t.Helper()
	for _, w := range wants {
		if !strings.Contains(out, w) {
			t.Errorf("%q lacks %q:\n%s", path, w, out)
		}
	}
}

func TestRenderPages(cur realm, t *testing.T) {
	owner := kittest.Addr("rtest-owner")
	ann, ben := kittest.Addr("rtest-ann"), kittest.Addr("rtest-ben")
	if why := register(cur, "gno.land/r/rtest/evil/v1", kit.Spec{
		Owner: owner,
		Title: "Evil [x](javascript:y) <b>",
		Blurb: hostile,
		Scene: "bg=cave;prop=chest@4,3;light=torch@2,0",
		Verbs: "pull",
	}); why != "" {
		t.Fatalf("register: %s", why)
	}
	if why := register(cur, "gno.land/r/rtest/plain/v1", kit.Spec{Owner: owner, Title: "Plain Room"}); why != "" {
		t.Fatalf("register: %s", why)
	}
	mustJoin(cur, t, owner, "rtest-owner")
	if why := panics(func() { world.Dig(cross(cur), "threshold", "rtestway", "evil", "out") }); why != "" {
		t.Fatalf("dig: %s", why)
	}
	if why := panics(func() { world.Dig(cross(cur), "evil", "east", "plain", "") }); why != "" {
		t.Fatalf("dig: %s", why)
	}
	mustJoin(cur, t, ann, "rtest-ann")
	mustDo(cur, t, "go rtestway")
	mustDo(cur, t, "'"+hostile)
	mustDo(cur, t, ":waves "+hostile)
	mustJoin(cur, t, ben, "rtest-ben")
	mustDo(cur, t, "go rtestway")
	mustDo(cur, t, "'hello [there](javascript:x)")

	b := "/r/nym-warren001/world/v1"
	home := render(t, "")
	wantAll(t, "", home, "# Warren", "](data:image/svg+xml;charset=utf-8,", "## The map", "## How to play", "## Build a room",
		"/p/nym-warren001/templates/v1", "/p/nym-warren001/kittest/v1", "$help&func=Join", "Walk in as a ghost",
		b+":ghost/threshold", "## Why strangers' code is safe here", "** here right now · **", "-max-deposit 500000ugnot",
		"Always send `-max-deposit`.", "-gas-fee 50000ugnot", "The fee is charged in full",
		"Each room adds its own verbs: `talk to warden` in the commons, `read atlas` in the library, `pull lever`",
		"*Live from **", "Owner: owner(cur), // you: the account that signs the addpkg",
		"**A shared world of rooms in pixel art and text, where every room is a realm some player wrote and deployed",
		"[github.com/OoJae/warren](https://github.com/OoJae/warren)",
		"return \"g1...\" // your own address", "[scene spec](/p/nym-warren001/scene/v1)", "-max-deposit 5000000ugnot",
		"until whoever governs listing ([gno.land/r/test/stewards/v2](/r/test/stewards/v2)) has read its code", "the Portal Hall (`portalhall`) gives each builder one")
	if strings.Contains(home, "1000000ugnot -gas") || strings.Contains(home, "answer shadow") {
		t.Errorf("the home page still charges 1 GNOT a command, or teaches the study's answer:\n%s", home)
	}
	// Only rooms with code, which whoever governs listing has read, are
	// featured (the worldgas z_render_home golden shows the cards): not
	// these scenery rooms, listed unread, however many visit them. And the
	// thesis comes before the picture.
	if strings.Contains(home, "## Featured rooms") || strings.Contains(home, "<gno-frame>") {
		t.Errorf("a scenery room is featured:\n%s", home)
	}
	if strings.Index(home, "every room is a realm some player wrote") > strings.Index(home, "](data:image/svg+xml") {
		t.Errorf("the home page shows its picture before saying what the Warren is:\n%s", home)
	}
	// The spawn, each featured room and the map are drawn; The Star Chart
	// is offered only where its three rooms are.
	if n := strings.Count(home, "](data:image/svg+xml;charset=utf-8,"); n != 2 {
		t.Errorf("the home page draws %d pictures, want the spawn and the map", n)
	}
	if strings.Contains(home, "Star Chart") {
		t.Errorf("the home page offers The Star Chart without its rooms:\n%s", home)
	}

	ghost := render(t, "ghost/evil")
	wantAll(t, "ghost/evil", ghost,
		"# Evil \\[x\\]\\(javascript:y\\) \\<b\\>",
		"Written by the room's author",
		"\\<script\\>alert\\(1\\)\\</script\\>",
		"label=\"out → The Threshold\"", "href=\""+b+":ghost/threshold\"",
		"label=\"east → Plain Room\"",
		"[rtest-ann]("+b+":@rtest-ann)", "[rtest-ben]("+b+":@rtest-ben)",
		"Room log", "**rtest-ann**: ", "hello \\[there\\]\\(javascript:x\\)",
		"$help&func=Do&command=look", "$help&func=Do&command=go+out", "func=Tip",
		"<gno-form exec=\"Do\">")
	// It has no handler, so its verbs are not offered, and no code of its
	// own runs in a visitor's transaction: no deposit warning.
	if strings.Contains(ghost, "This room understands") || strings.Contains(ghost, "[!WARNING]") {
		t.Errorf("verbs offered for a room without a handler:\n%s", ghost)
	}
	// The room's prose sits inside a foreign block.
	if i, j := strings.Index(ghost, "<gno-foreign"), strings.Index(ghost, "\\<script\\>"); i < 0 || j < i {
		t.Errorf("blurb outside its foreign block:\n%s", ghost)
	}

	room := render(t, "room/evil")
	wantAll(t, "room/evil", room, "| Slug | `evil` |", "gno.land/r/rtest/evil/v1", "[rtest-owner]("+b+":@rtest-owner)",
		"`out` → [The Threshold]", "Nobody has solved this room yet.", "func=Tip", "**Declared verbs:** `pull`", "| Since | block ")

	who := render(t, "@rtest-ann")
	wantAll(t, "@rtest-ann", who, "# rtest-ann", "Standing in **[Evil", "Nothing.", "go+out", b+":journey/rtest-ann")
	journey := render(t, "journey/rtest-ann")
	wantAll(t, "journey/rtest-ann", journey, "# rtest-ann's journey", "](data:image/svg+xml;charset=utf-8,", "→ [Evil")

	wantAll(t, "rooms", render(t, "rooms"), "- **[Plain Room]("+b+":ghost/plain)** · 0 visitors · 0 solves · 0 here · by g1wf6x…zlu3 · [record]("+b+":room/plain)")
	wantAll(t, "players", render(t, "players"), "- **[rtest-ben]("+b+":@rtest-ben)** in [Evil", "· 0 solved · ")
	wantAll(t, "changelog", render(t, "changelog"), "A way was dug from [The Threshold]", "`rtestway`", "was registered, owned by [rtest-owner]")

	for _, path := range []string{"ghost/nowhere", "room/nowhere", "@nobody-here", "journey/nobody-here", "rtest"} {
		wantAll(t, path, render(t, path), "# Lost in the dark")
	}
	// An unknown path is echoed back clipped.
	wantAll(t, "y*100", render(t, strings.Repeat("y", 100)), "*"+strings.Repeat("y", 64)+"…*")
	wantAll(t, "rooms?page=999999999", render(t, "rooms?page=999999999"), "*No rooms on this page.*", "[← Back to page 1]("+b+":rooms?page=1)")
	wantAll(t, "players?page=-3", render(t, "players?page=-3"), "- **[")
}

// TestRenderFuzz feeds the router hostile paths: every one must give a page
// (often "Lost in the dark"), never a panic, markup or a forbidden rune.
func TestRenderFuzz(t *testing.T) {
	paths := []string{
		"", "/", "//", "ghost", "ghost/", "ghost//", "ghost/a/b", "ghost/threshold/", "ghost/THRESHOLD", "ghost/../room/threshold",
		"room", "room/", "room/a/b", "@", "@@", "@/", "@nobody", "@<script>", "journey", "journey/", "journey/@x",
		"rooms?page=", "rooms?page=-1", "rooms?page=0", "rooms?page=abc", "rooms?page=1e9", "rooms?page=99999999999999999999",
		"players?page=999999999", "players?page=2&page=3", "rooms?", "?", "?page=2", "changelog/x", "changelog?x=<script>",
		"%00", "%2e%2e/%2f", "../", "..", "./ghost/threshold", "\x00", "\n# injected", "ghost/\n# injected",
		"ghost/<script>alert(1)</script>", "@[x](javascript:alert(1))", "ghost/\u202eevil", "ghost/\u2028", "ghost/日本",
		"ghost/" + strings.Repeat("a", 5000), strings.Repeat("ghost/", 500), strings.Repeat("%", 300), "ghost/{slug}", "{at}",
		"$help", "ghost/threshold$source", ":ghost/threshold", "ghost/threshold?x=1#frag", "room/threshold#",
	}
	// Combinations of the pieces above, deterministically.
	pieces := []string{"ghost/", "room/", "@", "journey/", "rooms", "?page=", "-1", "<", "[x](y)", "\u202e", "/", "threshold", "%", "\\"}
	for i := 0; i < 200; i++ {
		p := ""
		for k, x := 0, i*7919+13; k < 4; k++ {
			p += pieces[x%len(pieces)]
			x = x/len(pieces) + k*31
		}
		paths = append(paths, p)
	}
	for _, path := range paths {
		out := ""
		if why := panics(func() { out = world.Render(path) }); why != "" {
			t.Errorf("Render(%q) panicked: %s", path, why)
			continue
		}
		if !strings.Contains(out, "\n# ") {
			t.Errorf("Render(%q) gave no page:\n%s", path, out)
		}
		checkPage(t, path, out)
	}
}
