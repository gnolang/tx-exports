package release_relay

import (
	"strings"
	"testing"
)

func TestReleaseWorkflow(t *testing.T) {
	writer := address("owner")
	versions = nil
	configuredMaker = ""
	reviewer := address("reviewer")
	v1, v2 := strings.Repeat("a", 64), strings.Repeat("b", 64)
	check := func(got, want string) {
		if got != want {
			t.Fatalf("got %q want %q", got, want)
		}
	}
	check(enroll(writer, reviewer, v1), "configured maker only")
	configuredMaker = writer
	check(enroll(reviewer, writer, v1), "configured maker only")
	check(enroll(writer, writer, v1), "different reviewer required")
	check(enroll(writer, reviewer, "bad"), "invalid SHA-256")
	check(enroll(writer, reviewer, v1), "recorded")
	check(approve(writer, 1, v1), "reviewer only")
	check(approve(reviewer, 1, v1), "approved")
	check(replace(reviewer, 1, v2), "writer only")
	check(replace(writer, 1, v2), "recorded")
	check(replace(writer, 1, v1), "stale version")
	check(approve(reviewer, 1, v1), "stale version or digest")
	check(approve(reviewer, 2, v1), "stale version or digest")
	if !strings.Contains(Render(""), "Awaiting independent review") {
		t.Fatal("approval leaked across versions")
	}
	if !strings.Contains(Render("1"), "archived") {
		t.Fatal("history not available")
	}
	check(approve(reviewer, 2, v2), "approved")
	check(approve(reviewer, 2, v2), "already approved")
	if !strings.Contains(Render(""), "Independently approved") {
		t.Fatal("current approval missing")
	}
}

func TestRealmEntryPoints(cur realm, t *testing.T) {
	a := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	b := address("g1u932fag2u0e7u9t8y0v99uqdnt49ut9n5h8he4")
	v1, v2 := strings.Repeat("a", 64), strings.Repeat("b", 64)
	versions = nil
	configuredMaker = a
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginCaller(a)
	if got := Enroll(cross(cur), b, v1); got != "recorded" {
		t.Fatal(got)
	}
	if got := Approve(cross(cur), 1, v1); got != "reviewer only" {
		t.Fatal(got)
	}
	testing.SetRealm(testing.NewUserRealm(b))
	testing.SetOriginCaller(b)
	if got := Approve(cross(cur), 1, v1); got != "approved" {
		t.Fatal(got)
	}
	testing.SetRealm(testing.NewUserRealm(a))
	testing.SetOriginCaller(a)
	if got := Replace(cross(cur), 1, v2); got != "recorded" {
		t.Fatal(got)
	}
	testing.SetRealm(testing.NewUserRealm(b))
	testing.SetOriginCaller(b)
	if got := Approve(cross(cur), 1, v1); got != "stale version or digest" {
		t.Fatal(got)
	}
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/demo/unrelated"))
	if got := Approve(cross(cur), 2, v2); got != "direct user required" {
		t.Fatal(got)
	}
	testing.SetRealm(testing.NewUserRealm(b))
	if got := Approve(cross(cur), 2, v2); got != "approved" {
		t.Fatal(got)
	}
}
