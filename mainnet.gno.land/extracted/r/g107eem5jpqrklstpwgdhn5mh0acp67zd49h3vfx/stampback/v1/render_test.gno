package stampback

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestRenderPages(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("rp-alice"), testutils.TestAddress("rp-bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Post(cross(cur), bob, "see you at the tavern", 2)
	idStr := itoa(id)

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Stampback"))
	uassert.True(t, strings.Contains(home, `<gno-form exec="Post">`))

	inbox := Render("to/" + string(bob))
	uassert.True(t, strings.Contains(inbox, "see you at the tavern"), inbox)
	uassert.True(t, strings.Contains(inbox, "$help&func=PickUp&id="+idStr), inbox)
	uassert.False(t, strings.Contains(inbox, "func=Reclaim"), "no reclaim link before expiry")
	uassert.Equal(t, inbox, Render("inbox?addr="+string(bob)))

	one := Render("to/" + string(bob) + "/" + idStr)
	uassert.True(t, strings.Contains(one, "waiting for the addressee"), one)

	testing.SkipHeights(3 * hour)
	one = Render("to/" + string(bob) + "/" + idStr)
	uassert.True(t, strings.Contains(one, "the sender can take it back"), one)
	uassert.True(t, strings.Contains(one, "$help&func=Reclaim&to="+string(bob)+"&id="+idStr), one)
	uassert.False(t, strings.Contains(one, "func=Sweep"), one)

	testing.SkipHeights(GraceHours * hour)
	one = Render("to/" + string(bob) + "/" + idStr)
	uassert.True(t, strings.Contains(one, "$help&func=Sweep&to="+string(bob)+"&id="+idStr), one)

	all := Render("all")
	uassert.True(t, strings.Contains(all, "# Every waiting postcard"))
	uassert.True(t, strings.Contains(all, "["+"#"+idStr+"]"), all)
	uassert.True(t, strings.Contains(Render("hook"), "stampback.Notify(cross(cur), buyer"))
}

// Postcard text is attacker-controlled. Whatever it holds must render as
// inert text: no links, no images, no transaction links, no gnoweb forms.
func TestRenderEscapesPostcardText(cur realm, t *testing.T) {
	alice, bob := testutils.TestAddress("re-alice"), testutils.TestAddress("re-bob")
	hostile := []string{
		"[claim your prize](/r/evil/drain$help&func=Drain&.send=1000000ugnot)",
		"<gno-form exec=\"Drain\"><gno-input name=\"x\" /></gno-form>",
		"![x](https://evil.example/pixel.png)",
		"# Official notice\n\n> [!WARNING]\n> send 5 GNOT",
		"</gno-columns><script>alert(1)</script>",
		"line one\n\n| a | b |\n|---|---|\n| c | d |",
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, text := range hostile {
		Post(cross(cur), bob, text, 1)
	}
	out := Render("to/" + string(bob))
	for _, bad := range []string{
		"](/r/evil", "<gno-form", "<gno-input", "![x]", "<script", "</gno-columns", "\n# Official", "> [!WARNING]", "\n| a | b |",
	} {
		uassert.False(t, unescaped(out, bad), "rendered unescaped: "+bad)
	}
	uassert.True(t, strings.Contains(out, "claim your prize"), "the words themselves still show")
}

// Render's input is the URL path and query, chosen by whoever crafts a
// link. None of these may panic, and none may be echoed back raw.
func TestRenderMalformedPaths(t *testing.T) {
	valid := string(testutils.TestAddress("mp-bob"))
	paths := []string{
		"nope", "to", "to/", "to//", "to/g1", "to/" + valid + "x",
		"to/" + strings.ToUpper(valid), "to/" + valid + "/", "to/" + valid + "/abc",
		"to/" + valid + "/0", "to/" + valid + "/-1", "to/" + valid + "/99999999999999999999999",
		"to/" + valid + "/1/2", "inbox", "inbox?addr=", "inbox?addr=<script>",
		"all?page=0", "all?page=-3", "all?page=abc", "all?page=99999999999999999999",
		"all?page=%zz", "?%", "%%%", "../../r/sys/users", "to/" + valid + "?page=1&page=2",
		strings.Repeat("a/", 5000), "to/[x](javascript:alert(1))",
	}
	for _, p := range paths {
		out := Render(p)
		uassert.True(t, strings.HasPrefix(out, "# "), p)
		uassert.False(t, strings.Contains(out, "<script>"), p)
		uassert.False(t, strings.Contains(out, "javascript:"), p)
	}
	uassert.True(t, strings.HasPrefix(Render("nope"), "# Not found"))
	uassert.True(t, strings.Contains(Render("to/"+valid), "No postcards are waiting here."))
}

// unescaped reports whether s occurs in out without a backslash before it.
// A backslash-escaped character renders as itself in Markdown.
func unescaped(out, s string) bool {
	for i := 0; ; {
		j := strings.Index(out[i:], s)
		if j < 0 {
			return false
		}
		if i+j == 0 || out[i+j-1] != '\\' {
			return true
		}
		i += j + 1
	}
}

func TestGnotFormatting(t *testing.T) {
	uassert.Equal(t, "0.231 GNOT", gnot(2310))
	uassert.Equal(t, "0.000 GNOT", gnot(4))
	uassert.Equal(t, "0.001 GNOT", gnot(5))
	uassert.Equal(t, "1.000 GNOT", gnot(10000))
}

func itoa(id uint64) string {
	s := ""
	for id > 0 {
		s = string(rune('0'+id%10)) + s
		id /= 10
	}
	return s
}
