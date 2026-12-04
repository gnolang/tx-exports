package ledgerwatch

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	ledger "gno.land/r/g1yp70lryjytgqsn42fqq6d92l0p3l2lh43kqh5e/realmledger/v2"
)

func TestRenderReadsTheLedger(cur realm, t *testing.T) {
	uassert.True(t, strings.Contains(Render(""), "no project 1"), "empty ledger")
	uassert.True(t, strings.Contains(Render("abc"), "Use a project ID"), "not a number")

	testing.SetRealm(testing.NewUserRealm(testutils.TestAddress("alice")))
	old := ledger.Register(cross(cur), "old app")
	next := ledger.Register(cross(cur), "new app")
	ledger.Publish(cross(cur), old, "v1", "gno.land/r/example/old", "https://example.org/old", "first")
	ledger.Publish(cross(cur), next, "v2", "gno.land/r/example/new", "https://example.org/new", "second")
	ledger.Retire(cross(cur), old)
	ledger.Replace(cross(cur), old, next)

	got := Render("1")
	for _, want := range []string{"Project 1", "`v1` at `gno.land/r/example/old`", "Retired by its publisher", "project 2", "`v2` at `gno.land/r/example/new`", "does not verify"} {
		uassert.True(t, strings.Contains(got, want), "retired project shows "+want)
	}
	active := Render("2")
	uassert.True(t, strings.Contains(active, "`v2` at"), "active project shows its latest notice")
	uassert.False(t, strings.Contains(active, "Retired"), "active project is not marked retired")
	uassert.True(t, strings.Contains(Render("3"), "no project 3"), "past the end")
}
