package catalog

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

const path = "gno.land/r/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/guestbook"

var hash = strings.Repeat("ab", 32)

func reset() {
	admin = testutils.TestAddress("admin")
	releases, known, latest = avl.Tree{}, avl.Tree{}, avl.Tree{}
}

func TestRegister(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(admin))
	Register(cross(cur), "guestbook", "1.0.0", path, hash, "Leave a message")
	got := Render("json")
	for _, want := range []string{`"total":1`, `"slug":"guestbook"`, `"version":"1.0.0"`, `"hash":"` + hash + `"`} {
		if !strings.Contains(got, want) {
			t.Errorf("missing %s in %s", want, got)
		}
	}
	if !strings.Contains(Render(""), hash) {
		t.Error("hash missing from page")
	}
}

func TestOnlyAdmin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(admin))
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("mallory")))
	if r := revive(func() { Register(cross(cur), "guestbook", "1.0.0", path, hash, "x") }); r == nil {
		t.Fatal("a stranger registered a template")
	}
}

func TestVersionsAreAppendOnly(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(admin))
	other := strings.Repeat("cd", 32)
	Register(cross(cur), "guestbook", "1.0.0", path, hash, "first")
	if r := revive(func() { Register(cross(cur), "guestbook", "1.0.0", path, other, "changed") }); r == nil {
		t.Fatal("an existing version was replaced")
	}
	Register(cross(cur), "guestbook", "1.1.0", path+"/v2", other, "second")
	if got := Render("json"); !strings.Contains(got, other) || strings.Contains(got, hash) {
		t.Errorf("latest is wrong: %s", got)
	}
	if got := Render("history/1"); !strings.Contains(got, other) || !strings.Contains(got, hash) {
		t.Errorf("history is incomplete: %s", got)
	}
}

func TestRejectsBadInput(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(admin))
	bad := [][5]string{
		{"", "1.0.0", path, hash, "x"},
		{"../etc", "1.0.0", path, hash, "x"},
		{"Guestbook", "1.0.0", path, hash, "x"},
		{"guestbook", "latest", path, hash, "x"},
		{"guestbook", "1.0.0", "example.com/r/x", hash, "x"},
		{"guestbook", "1.0.0", path + ")[x](y", hash, "x"},
		{"guestbook", "1.0.0", path, "abc", "x"},
		{"guestbook", "1.0.0", path, strings.Repeat("AB", 32), "x"},
		{"guestbook", "1.0.0", path, hash, ""},
		{"guestbook", "1.0.0", path, hash, strings.Repeat("a", 141)},
	}
	for i, c := range bad {
		if r := revive(func() { Register(cross(cur), c[0], c[1], c[2], c[3], c[4]) }); r == nil {
			t.Errorf("case %d was accepted", i)
		}
	}
}
