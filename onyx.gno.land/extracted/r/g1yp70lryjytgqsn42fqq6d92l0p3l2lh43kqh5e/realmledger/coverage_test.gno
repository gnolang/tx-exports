package realmledger

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestRegisterNameBounds(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	for _, name := range []string{"", "  ", strings.Repeat("x", 81), "bad\nname", "bad`name", "café"} {
		if _, err := Register(cross(cur), name); err == nil {
			t.Fatalf("accepted invalid name %q", name)
		}
	}
	if _, err := Register(cross(cur), strings.Repeat("x", 80)); err != nil {
		t.Fatal(err)
	}
}

func TestNameIsScopedToPublisher(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	if _, err := Register(cross(cur), "Shared name"); err != nil {
		t.Fatal(err)
	}
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	if _, err := Register(cross(cur), "Shared name"); err != nil {
		t.Fatal(err)
	}
}

func TestInvalidProjectIds(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	for _, id := range []int{-1, 0, 1} {
		if Publish(cross(cur), id, "v1", "gno.land/r/a/b", "https://example.org", "note") == nil || Retire(cross(cur), id) == nil {
			t.Fatalf("accepted project ID %d", id)
		}
	}
}

func TestCrossRealmCallerRejected(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, err := Register(cross(cur), "direct only")
	if err != nil {
		t.Fatal(err)
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/forwarder"))
	if _, err := Register(cross(cur), "forwarded"); err == nil {
		t.Fatal("cross-realm registration accepted")
	}
	if Publish(cross(cur), id, "v1", "gno.land/r/a/b", "https://example.org", "note") == nil || Retire(cross(cur), id) == nil || Replace(cross(cur), id, id) == nil {
		t.Fatal("cross-realm mutation accepted")
	}
}

func TestNoticeFieldBounds(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, err := Register(cross(cur), "bounds")
	if err != nil {
		t.Fatal(err)
	}
	for _, version := range []string{"", strings.Repeat("v", 41), "`"} {
		if Publish(cross(cur), id, version, "gno.land/r/a/b", "https://example.org", "note") == nil {
			t.Fatalf("accepted version %q", version)
		}
	}
	for _, note := range []string{"", strings.Repeat("n", 281), "bad\nline", "bad`code"} {
		if Publish(cross(cur), id, "v1", "gno.land/r/a/b", "https://example.org", note) == nil {
			t.Fatalf("accepted note %q", note)
		}
	}
	if err := Publish(cross(cur), id, strings.Repeat("v", 40), "gno.land/r/a/b", "https://example.org", strings.Repeat("n", 280)); err != nil {
		t.Fatal(err)
	}
}

func TestUnsafeLinksRejected(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, _ := Register(cross(cur), "links")
	for _, source := range []string{"http://example.org", "https://", "https://a.example/) [bad](https://evil.example", "https://a.example/\\evil", "https://a.example/\nheader", "https://" + strings.Repeat("x", 193)} {
		if Publish(cross(cur), id, "v1", "gno.land/r/a/b", source, "note") == nil {
			t.Fatalf("accepted source %q", source)
		}
	}
	for _, path := range []string{"gno.land/r/", "gno.land/p/a/b", "gno.land/r/a/)bad", "gno.land/r/" + strings.Repeat("x", 150)} {
		if Publish(cross(cur), id, "v1", path, "https://example.org", "note") == nil {
			t.Fatalf("accepted realm %q", path)
		}
	}
}

func TestRetirementIsPermanent(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, _ := Register(cross(cur), "retire")
	if Retire(cross(cur), id) != nil || Retire(cross(cur), id) == nil {
		t.Fatal("retirement must succeed once")
	}
}

func TestReplaceAfterRetire(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, _ := Register(cross(cur), "old")
	next, _ := Register(cross(cur), "new")
	if Replace(cross(cur), id, next) == nil {
		t.Fatal("replaced active project")
	}
	if Retire(cross(cur), id) != nil || Replace(cross(cur), id, next) != nil {
		t.Fatal("replacement failed")
	}
	if !strings.Contains(Render("project/1"), ":project/2") {
		t.Fatal("successor link missing")
	}
	if Replace(cross(cur), id, next) == nil {
		t.Fatal("replacement changed twice")
	}
}

func TestReplaceRejectsOtherOwner(cur realm, t *testing.T) {
	projects = nil
	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))
	id, _ := Register(cross(cur), "old")
	Retire(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("bob")))
	next, _ := Register(cross(cur), "other")
	if Replace(cross(cur), id, next) == nil {
		t.Fatal("non-owner replaced project")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if Replace(cross(cur), id, next) == nil {
		t.Fatal("other owner's successor accepted")
	}
}

func TestReplaceRejectsCyclesAndRetiredSuccessor(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	a, _ := Register(cross(cur), "a")
	b, _ := Register(cross(cur), "b")
	Retire(cross(cur), a)
	Retire(cross(cur), b)
	if Replace(cross(cur), a, b) == nil || Replace(cross(cur), b, a) == nil || Replace(cross(cur), a, a) == nil {
		t.Fatal("invalid replacement accepted")
	}
}

func TestEmptyIndexAndInvalidPages(t *testing.T) {
	projects = nil
	if !strings.Contains(Render(""), "No projects yet") {
		t.Fatal("empty state missing")
	}
	for _, path := range []string{"-1", "50", "garbage", "project/", "project/1/0/extra", "notice/1/1"} {
		if !strings.Contains(Render(path), "not found") {
			t.Fatalf("invalid path accepted: %s", path)
		}
	}
}

func TestNoticeDetailsContainSafeLinks(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, _ := Register(cross(cur), "links")
	if err := Publish(cross(cur), id, "v1", "gno.land/r/example/app", "https://example.org/releases/v1", "First release"); err != nil {
		t.Fatal(err)
	}
	out := Render("notice/1/1")
	for _, expected := range []string{"First release", "https://onyx.testnets.gno.land/r/example/app", "https://example.org/releases/v1", "not verified", "Project history"} {
		if !strings.Contains(out, expected) {
			t.Fatalf("missing %q", expected)
		}
	}
}

func TestNoticeHistoryPagination(cur realm, t *testing.T) {
	projects = nil
	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	id, _ := Register(cross(cur), "history")
	for i := 1; i <= 6; i++ {
		if err := Publish(cross(cur), id, "v"+strconv.Itoa(i), "gno.land/r/a/b", "https://example.org", "release"); err != nil {
			t.Fatal(err)
		}
	}
	newest, oldest := Render("project/1"), Render("project/1/1")
	if !strings.Contains(newest, "`v6`") || strings.Contains(newest, "`v1`") || !strings.Contains(newest, "Older notices") || !strings.Contains(oldest, "`v1`") || !strings.Contains(oldest, "Newer notices") || !strings.Contains(Render("project/1/2"), "not found") {
		t.Fatal("history pagination incorrect")
	}
}

func TestNoticeMissingAndMalformed(t *testing.T) {
	projects = []project{{name: "example"}}
	for _, path := range []string{"notice/1", "notice/1/0", "notice/1/-1", "notice/1/1", "notice/1/x", "notice/1/1/extra"} {
		if !strings.Contains(Render(path), "not found") {
			t.Fatalf("invalid notice path accepted: %s", path)
		}
	}
}
