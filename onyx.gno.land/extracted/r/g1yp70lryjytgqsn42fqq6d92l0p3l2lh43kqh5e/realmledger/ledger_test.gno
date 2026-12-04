package realmledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestLifecycle(cur realm, t *testing.T) {
	projects = nil
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))
	id, err := Register(cross(cur), "Example project")
	if err != nil || id != 1 {
		t.Fatalf("registration: %d %v", id, err)
	}
	if _, err := Register(cross(cur), "Example project"); err == nil {
		t.Fatal("duplicate registration accepted")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if Publish(cross(cur), id, "v1", "gno.land/r/example/app", "https://example.org/release", "initial") == nil {
		t.Fatal("non-owner published")
	}
	if Retire(cross(cur), id) == nil {
		t.Fatal("non-owner retired")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if err := Publish(cross(cur), id, "v1", "gno.land/r/example/app", "https://example.org/release", "initial"); err != nil {
		t.Fatal(err)
	}
	if Publish(cross(cur), id, "v1", "gno.land/r/example/app", "https://example.org/release", "duplicate") == nil {
		t.Fatal("duplicate version accepted")
	}
	if !strings.Contains(Render("project/1"), "initial") || !strings.Contains(Render(""), alice.String()) {
		t.Fatal("missing published content")
	}
	if err := Retire(cross(cur), id); err != nil {
		t.Fatal(err)
	}
	if Publish(cross(cur), id, "v2", "gno.land/r/example/app", "https://example.org/release", "after retirement") == nil {
		t.Fatal("retired project accepted publication")
	}
	if !strings.Contains(Render("project/1"), "Retired") || !strings.Contains(Render("project/1"), "initial") {
		t.Fatal("retirement hid history")
	}
}

func TestPaginationAndLimits(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	for i := 0; i < 11; i++ {
		if _, err := Register(cross(cur), "Project "+strconv.Itoa(i)); err != nil {
			t.Fatal(err)
		}
	}
	if !strings.Contains(Render("0"), "Next page") || !strings.Contains(Render("1"), "Previous page") || !strings.Contains(Render("1"), "`Project 10`") || strings.Contains(Render("0"), "`Project 10`") {
		t.Fatal("incorrect index pagination")
	}
	for i := 0; i < 50; i++ {
		if err := Publish(cross(cur), 1, strconv.Itoa(i), "gno.land/r/example/app", "https://example.org", "release"); err != nil {
			t.Fatal(err)
		}
	}
	if Publish(cross(cur), 1, "overflow", "gno.land/r/example/app", "https://example.org", "release") == nil {
		t.Fatal("notice limit not enforced")
	}
}

func TestValidation(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	if _, err := Register(cross(cur), "bad`name"); err == nil {
		t.Fatal("unsafe name accepted")
	}
	id, err := Register(cross(cur), "Example")
	if err != nil {
		t.Fatal(err)
	}
	if Publish(cross(cur), id, "v1", "javascript:bad", "https://example.org", "note") == nil || Publish(cross(cur), id, "v1", "gno.land/r/example/app", "http://example.org", "note") == nil || Publish(cross(cur), id, "v1", "gno.land/r/example/app", "https://example.org", "bad\nheading") == nil {
		t.Fatal("invalid notice accepted")
	}
	if !strings.Contains(Render("project/999"), "not found") || !strings.Contains(Render("-1"), "not found") {
		t.Fatal("invalid paths not handled")
	}
}
