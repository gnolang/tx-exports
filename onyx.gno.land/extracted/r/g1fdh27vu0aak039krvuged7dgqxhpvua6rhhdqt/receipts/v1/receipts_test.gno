package receipts

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// Real SHA-256 values, computed with `shasum -a 256`:
// helloHash is "hello\n", otherHash is "hellp\n" (one byte changed).
const (
	helloHash = "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03"
	otherHash = "bf8c83416f31143ee2fa5db7ebbbb54589626c4c2046a91d28545bc403e3cda6"
)

func reset() {
	all = nil
	byEvent = avl.Tree{}
	byHash = avl.Tree{}
	byFiler = avl.Tree{}
	seen = avl.Tree{}
}

func TestRecordAndVerify(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Record(cross(cur), "gnome-tavern-2026", "README.pdf", strings.ToUpper(helloHash), "sent 12-17 KST (self-declared)")

	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())
	uassert.True(t, Verify(id, helloHash), "same hash must match")
	uassert.True(t, Verify(id, strings.ToUpper(helloHash)), "case must not matter")
	uassert.False(t, Verify(id, otherHash), "a changed byte must not match")
	uassert.False(t, Verify(99, helloHash), "unknown id must not match")
	uassert.False(t, Verify(0, helloHash))

	event, title, hash, note, filer, height, _, ok := Get(id)
	uassert.True(t, ok)
	uassert.Equal(t, "gnome-tavern-2026", event)
	uassert.Equal(t, "README.pdf", title)
	uassert.Equal(t, helloHash, hash, "hash is stored lowercase")
	uassert.Equal(t, "sent 12-17 KST (self-declared)", note)
	uassert.Equal(t, alice, filer, "filer is the signer, not an argument")
	uassert.True(t, height > 0)

	_, _, _, _, _, _, _, ok = Get(2)
	uassert.False(t, ok)
}

func TestDuplicateRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Record(cross(cur), "event-a", "file", helloHash, "")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "already recorded as receipt #1", func() {
		Record(cross(cur), "event-a", "same file again", helloHash, "")
	})

	// Same hash under another event, or by another filer, is a new receipt.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, 2, Record(cross(cur), "event-b", "file", helloHash, ""))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, 3, Record(cross(cur), "event-a", "file", helloHash, ""))

	uassert.Equal(t, "1,2,3", IDsForHash(helloHash))
	uassert.Equal(t, "", IDsForHash(otherHash))
}

func TestRejectsBadInput(cur realm, t *testing.T) {
	reset()
	cases := []struct {
		event, title, hash, note, msg string
	}{
		{"", "t", helloHash, "", "event must be 1-48 characters"},
		{strings.Repeat("a", 49), "t", helloHash, "", "event must be 1-48 characters"},
		{"Event", "t", helloHash, "", "event may only use a-z, 0-9 and '-'"},
		{"a/b", "t", helloHash, "", "event may only use a-z, 0-9 and '-'"},
		{"a:b", "t", helloHash, "", "event may only use a-z, 0-9 and '-'"},
		{"-a", "t", helloHash, "", "event cannot start or end with '-'"},
		{"ok", "", helloHash, "", "title must be 1-100 bytes"},
		{"ok", strings.Repeat("x", 101), helloHash, "", "title must be 1-100 bytes"},
		{"ok", "two\nlines", helloHash, "", "title cannot contain control characters or line breaks"},
		{"ok", "t", helloHash, strings.Repeat("n", 201), "note must be 0-200 bytes"},
		{"ok", "t", helloHash[:8], "", "sha256 must be 64 hex characters (the full hash, not a prefix)"},
		{"ok", "t", strings.Repeat("g", 64), "", "sha256 must be hex (0-9, a-f)"},
	}
	for _, c := range cases {
		testing.SetRealm(testing.NewUserRealm(alice))
		uassert.AbortsWithMessage(t, cur, c.msg, func() {
			Record(cross(cur), c.event, c.title, c.hash, c.note)
		}, c.event+"/"+c.title)
	}
	uassert.Equal(t, 0, Count(), "nothing is stored after a rejected call")
}

func TestRender(cur realm, t *testing.T) {
	reset()
	home := Render("")
	uassert.True(t, strings.Contains(home, "_No receipts yet._"), home)

	testing.SetRealm(testing.NewUserRealm(alice))
	Record(cross(cur), "gnome-tavern-2026", "demo [click](https://evil.example) |x|", helloHash, "<b>hi</b>")

	home = Render("")
	uassert.True(t, strings.Contains(home, "Receipts: **1**"), home)
	uassert.True(t, strings.Contains(home, "[gnome-tavern-2026](:e/gnome-tavern-2026) · 1"), home)

	one := Render("r/1")
	uassert.True(t, strings.Contains(one, "`"+helloHash+"`"), one)
	uassert.True(t, strings.Contains(one, `demo \[click\]\(https://evil.example\) \|x\|`), "title is escaped: "+one)
	uassert.True(t, strings.Contains(one, `\<b\>hi\</b\>`), "note is escaped: "+one)
	uassert.True(t, strings.Contains(one, "Note (self-declared)"), one)
	uassert.True(t, strings.Contains(one, "[check](:v/1/"+helloHash+")"), one)

	uassert.True(t, strings.Contains(Render("v/1/"+helloHash), "✅ Match"))
	uassert.True(t, strings.Contains(Render("v/1/"+strings.ToUpper(helloHash)), "✅ Match"))
	uassert.True(t, strings.Contains(Render("v/1/"+otherHash), "❌ No match"))
	uassert.True(t, strings.Contains(Render("v/7/"+helloHash), "Receipt not found"))
	uassert.True(t, strings.Contains(Render("r/7"), "Receipt not found"))
	uassert.True(t, strings.Contains(Render("r/abc"), "Receipt not found"))

	uassert.True(t, strings.Contains(Render("h/"+helloHash), "1 receipt(s)"))
	uassert.True(t, strings.Contains(Render("h/"+otherHash), "_No receipt carries this hash._"))
	uassert.True(t, strings.Contains(Render("e/gnome-tavern-2026"), "1 receipt(s)"))
	uassert.True(t, strings.Contains(Render("e/nope"), "_No receipts for this event._"))
	uassert.True(t, strings.Contains(Render("a/"+alice.String()), "1 receipt(s)"))
	uassert.True(t, strings.Contains(Render("a/"+bob.String()), "_No receipts from this address._"))
}

func TestHomeShowsLatestTenOnly(cur realm, t *testing.T) {
	reset()
	for i := 0; i < 12; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		// Each loop uses a different event so the duplicate rule does not trigger.
		Record(cross(cur), "e"+strings.Repeat("x", i), "file", helloHash, "")
	}
	home := Render("")
	uassert.True(t, strings.Contains(home, "[12](:r/12)"), "newest is shown")
	uassert.False(t, strings.Contains(home, "[2](:r/2)"), "older than the latest ten is not shown")
	uassert.True(t, len(home) < 4000, "home page stays under gnomcp's render cap")

	for i := 12; i < 25; i++ {
		testing.SetRealm(testing.NewUserRealm(alice))
		Record(cross(cur), "e"+strings.Repeat("x", i), "file", helloHash, "")
	}
	home = Render("")
	uassert.True(t, strings.Contains(home, "… and 5 more."), "events list is capped at 20")
	uassert.True(t, len(home) < 4000, "still under the cap with 25 events")
}
