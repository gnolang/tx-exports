package members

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
	byAddress, byName, order, nextSeq = avl.Tree{}, avl.Tree{}, avl.Tree{}, 1
}

func TestJoinRenameLeave(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "alice")
	if Count() != 1 || NameOf(alice) != "alice" || AddressOf("alice") != alice {
		t.Fatal("join failed")
	}
	Rename(cross(cur), "baker_al")
	if NameOf(alice) != "baker_al" || AddressOf("alice") != "" {
		t.Fatal("rename failed")
	}
	if !strings.Contains(Render("json"), `"name":"baker_al"`) || !strings.Contains(Render("who/"+alice.String()), "baker_al") {
		t.Errorf("render: %s", Render("json"))
	}
	Leave(cross(cur))
	if Count() != 0 || NameOf(alice) != "" || AddressOf("baker_al") != "" || Render("who/"+alice.String()) != "null" {
		t.Fatal("leave failed")
	}
}

func TestOneProfilePerAddress(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "alice")
	if r := revive(func() { Join(cross(cur), "alice2") }); r == nil {
		t.Fatal("joined twice")
	}
}

func TestNamesAreUnique(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "crust")
	testing.SetRealm(testing.NewUserRealm(bob))
	if r := revive(func() { Join(cross(cur), "crust") }); r == nil {
		t.Fatal("took a name in use")
	}
	Join(cross(cur), "bob")
	if r := revive(func() { Rename(cross(cur), "crust") }); r == nil {
		t.Fatal("renamed to a name in use")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Leave(cross(cur))
	testing.SetRealm(testing.NewUserRealm(bob))
	Rename(cross(cur), "crust")
}

func TestOnlyTheOwnerChangesAProfile(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Join(cross(cur), "alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	if r := revive(func() { Rename(cross(cur), "hacked") }); r == nil {
		t.Error("a non-member renamed")
	}
	if r := revive(func() { Leave(cross(cur)) }); r == nil {
		t.Error("a non-member left")
	}
	if NameOf(alice) != "alice" || Count() != 1 {
		t.Error("alice's profile changed")
	}
}

func TestNameRules(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for _, name := range []string{"", "ab", strings.Repeat("a", MaxName+1), "Alice", "1abc", "_abc", "a b c", "abc!", "ab\ncd", "émile", "[x](y)"} {
		if r := revive(func() { Join(cross(cur), name) }); r == nil {
			t.Errorf("accepted %q", name)
		}
	}
	Join(cross(cur), "a-b_c9")
}

func TestPaging(cur realm, t *testing.T) {
	reset()
	for i := 1; i <= 25; i++ {
		testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("user" + strconv.Itoa(i))))
		Join(cross(cur), "user"+strconv.Itoa(i))
	}
	first, second := Render("json"), Render("json/2")
	if !strings.Contains(first, `"total":25,"page":1,"pages":2`) {
		t.Errorf("first page: %s", first)
	}
	if !strings.Contains(first, `"name":"user1"`) || strings.Contains(first, `"name":"user21"`) || !strings.Contains(second, `"name":"user21"`) {
		t.Error("members are on the wrong page")
	}
	if strings.Contains(Render("page/<script>"), "<script>") {
		t.Error("path was echoed")
	}
}
