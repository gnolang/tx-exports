package guestbook

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func reset() {
	entries, lastSign, nextID = avl.Tree{}, avl.Tree{}, 1
}

func TestSign(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	if id := Sign(cross(cur), "  Fresh bread  "); id != 1 {
		t.Fatalf("id = %d", id)
	}
	if Count() != 1 {
		t.Fatalf("count = %d", Count())
	}
	got := Render("")
	if !strings.Contains(got, "Fresh bread") || !strings.Contains(got, short(alice)) {
		t.Errorf("message missing from page: %s", got)
	}
}

func short(a address) string { return a.String()[:8] }

func TestSignRejectsBadText(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, text := range []string{"", "   ", "two\nlines", strings.Repeat("a", MaxMessage+1)} {
		if r := revive(func() { Sign(cross(cur), text) }); r == nil {
			t.Errorf("accepted %d bytes", len(text))
		}
	}
	if Count() != 0 {
		t.Errorf("count = %d", Count())
	}
	Sign(cross(cur), strings.Repeat("é", MaxMessage))
}

func TestCooldown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Sign(cross(cur), "one")
	if r := revive(func() { Sign(cross(cur), "two") }); r == nil {
		t.Fatal("second message was accepted during the cooldown")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Sign(cross(cur), "bob is not blocked by alice")
	testing.SkipHeights(Cooldown)
	testing.SetRealm(testing.NewUserRealm(alice))
	Sign(cross(cur), "two")
	if Count() != 3 {
		t.Errorf("count = %d", Count())
	}
}

func TestRemoveDoesNotResetCooldown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "one")
	Remove(cross(cur), id)
	if r := revive(func() { Sign(cross(cur), "two") }); r == nil {
		t.Error("removing a message reset the cooldown")
	}
}

func TestRemove(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := Sign(cross(cur), "mine")
	testing.SetRealm(testing.NewUserRealm(bob))
	if r := revive(func() { Remove(cross(cur), id) }); r == nil {
		t.Fatal("bob removed a message from alice")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Remove(cross(cur), id)
	if Count() != 0 {
		t.Errorf("count = %d", Count())
	}
	if r := revive(func() { Remove(cross(cur), id) }); r == nil {
		t.Error("removed a missing message")
	}
}

func TestPaging(cur realm, t *testing.T) {
	reset()
	for i := 1; i <= 12; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("user" + strconv.Itoa(i))))
		Sign(cross(cur), "message-"+strconv.Itoa(i)+"-end")
	}
	first, second := Render("json"), Render("json/2")
	if !strings.Contains(first, `"total":12,"page":1,"pages":2`) {
		t.Errorf("first page: %s", first)
	}
	if strings.Index(first, "message-12-end") > strings.Index(first, "message-11-end") {
		t.Error("newest message is not first")
	}
	if strings.Contains(first, "message-2-end") || !strings.Contains(second, "message-2-end") {
		t.Error("message 2 is on the wrong page")
	}
	if Render("json/99") != second {
		t.Error("a page past the end should show the last page")
	}
}

func TestRenderEscapesMarkdown(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Sign(cross(cur), `[free](https://evil.example) <script> "q"`)
	page := Render("")
	if strings.Contains(page, "[free](") || strings.Contains(page, "<script>") {
		t.Errorf("unescaped text: %s", page)
	}
	if strings.Contains(Render("page/<script>"), "<script>") {
		t.Error("path was echoed")
	}
	if !strings.Contains(Render("json"), `<script> \"q\"`) {
		t.Errorf("json: %s", Render("json"))
	}
}
