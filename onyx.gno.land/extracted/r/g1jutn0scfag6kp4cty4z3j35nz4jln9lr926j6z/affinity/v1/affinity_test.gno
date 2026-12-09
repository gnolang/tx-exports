package affinity

import (
	"strings"
	"testing"

	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice    = testutils.TestAddress("alice")
	bob      = testutils.TestAddress("bob")
	carol    = testutils.TestAddress("carol")
	stranger = testutils.TestAddress("stranger")

	testHeir  = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/heirtest"
	extPath   = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/exttest"
	otherPath = "gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/other"
)

// admin stands in for the deployer. Under gno test, init runs with no
// transaction around it, so OriginCaller is empty there; on chain it is the
// MsgAddPackage signer. reset installs admin the way init installs the signer.
var admin = testutils.TestAddress("admin")

// reset puts the realm back to its deploy state. Realm globals live for the
// whole test binary and examples run after every Test.
func reset() {
	g = mustGraph()
	extension = ""
	owner = ownable.NewWithAddress(admin)
}

func TestSetIsAlwaysTheCaller(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	Set(cross(cur), alice, "", 60)

	r := Reader()
	uassert.Equal(t, 60, r.Mutual("", alice, bob))
	e, ok := r.Edge("", alice, bob)
	uassert.True(t, ok)
	uassert.Equal(t, 80, e.Weight)

	testing.SetRealm(testing.NewUserRealm(alice))
	Propose(cross(cur), bob, "")
	uassert.Equal(t, 1, len(r.Matches("", bob)))

	testing.SetRealm(testing.NewUserRealm(bob))
	Remove(cross(cur), alice, "")
	uassert.Equal(t, 0, len(r.Matches("", alice)), "removing the edge dissolves the match")
}

func TestOwnerPowersAreTheOwners(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "unauthorized", func() { Pause(cross(cur), testHeir) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "unauthorized", func() { Freeze(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "unauthorized", func() { AllowExtension(cross(cur), extPath) })
	uassert.Equal(t, "live", State())
}

func TestPausedHeirFreesAndMigratesOnly(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(bob))
	Set(cross(cur), alice, "", 70)
	rows := Rows()

	testing.SetRealm(testing.NewUserRealm(Owner()))
	Pause(cross(cur), testHeir)
	uassert.Equal(t, "paused", State())
	uassert.Equal(t, testHeir, Heir())

	// Nobody writes, users included.
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "paused", func() { Set(cross(cur), alice, "", 10) })

	// A stranger realm, or a user, cannot act as the heir.
	testing.SetRealm(testing.NewCodeRealm(otherPath))
	uassert.AbortsContains(t, cur, "is not the heir", func() { Free(cross(cur), "o//"+alice.String()+"/"+bob.String()) })
	testing.SetRealm(testing.NewUserRealm(stranger))
	uassert.AbortsContains(t, cur, "is not the heir", func() { Migrate(cross(cur), 1) })

	// The heir cannot write either: its only powers are free and migrate.
	testing.SetRealm(testing.NewCodeRealm(testHeir))
	uassert.AbortsContains(t, cur, "paused", func() { Set(cross(cur), alice, "", 10) })

	testing.SetRealm(testing.NewCodeRealm(testHeir))
	Free(cross(cur), "o//"+alice.String()+"/"+bob.String())
	uassert.Equal(t, rows-1, Rows())

	testing.SetRealm(testing.NewCodeRealm(testHeir))
	got := Migrate(cross(cur), 3)
	uassert.Equal(t, 3, len(got))
	uassert.Equal(t, rows-4, Rows())

	// Once the heir has acted, the owner cannot take it back.
	testing.SetRealm(testing.NewUserRealm(Owner()))
	uassert.AbortsContains(t, cur, "already taken", func() { Resume(cross(cur)) })
}

func TestPauseThenResume(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(Owner()))
	Pause(cross(cur), testHeir)
	testing.SetRealm(testing.NewUserRealm(Owner()))
	Resume(cross(cur))
	uassert.Equal(t, "live", State())
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 5)
	uassert.Equal(t, 5, Reader().Out("", alice, 1)[0].Weight)
}

func TestFrozenNobodyWrites(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(Owner()))
	Freeze(cross(cur))
	uassert.Equal(t, "frozen", State())

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "frozen", func() { Set(cross(cur), bob, "", 10) })
	testing.SetRealm(testing.NewUserRealm(Owner()))
	uassert.AbortsContains(t, cur, "frozen", func() { Set(cross(cur), bob, "", 10) })
	testing.SetRealm(testing.NewUserRealm(Owner()))
	uassert.AbortsContains(t, cur, "only a live map can be paused", func() { Pause(cross(cur), testHeir) })
	testing.SetRealm(testing.NewCodeRealm(testHeir))
	uassert.AbortsContains(t, cur, "only a paused map has an heir", func() { Free(cross(cur), "o//x/y") })
	uassert.Equal(t, 80, Reader().Out("", alice, 1)[0].Weight, "reads keep working")
}

func TestExtensionWritesForTheSignerOnly(cur realm, t *testing.T) {
	reset()
	testing.SetOriginCaller(carol)
	testing.SetRealm(testing.NewCodeRealm(extPath))
	uassert.AbortsContains(t, cur, "not the registered extension", func() { ExtSet(cross(cur), bob, "", 40) })

	testing.SetRealm(testing.NewUserRealm(Owner()))
	AllowExtension(cross(cur), extPath)
	uassert.Equal(t, extPath, Extension())

	testing.SetOriginCaller(carol)
	testing.SetRealm(testing.NewCodeRealm(extPath))
	ExtSet(cross(cur), bob, "", 40)
	e, ok := Reader().Edge("", carol, bob)
	uassert.True(t, ok, "attributed to the signer")
	uassert.Equal(t, 40, e.Weight)

	// Another realm still cannot, and a user calling directly cannot either.
	testing.SetRealm(testing.NewCodeRealm(otherPath))
	uassert.AbortsContains(t, cur, "not the registered extension", func() { ExtSet(cross(cur), bob, "", 40) })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "not the registered extension", func() { ExtSet(cross(cur), bob, "", 40) })
}

func TestSnapshotPinsTheGraph(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 80)
	testing.SetRealm(testing.NewUserRealm(carol))
	id := Snapshot(cross(cur))
	testing.SetRealm(testing.NewUserRealm(alice))
	Set(cross(cur), bob, "", 10)

	uassert.Equal(t, 80, SnapshotReader(id).Out("", alice, 1)[0].Weight)
	uassert.Equal(t, 10, Reader().Out("", alice, 1)[0].Weight)
	uassert.True(t, SnapshotReader(id+1) == nil, "no such pin")
}

func TestRenderEscapesAndRoutes(t *testing.T) {
	uassert.True(t, strings.Contains(Render("nope"), "No such address"))
	uassert.True(t, strings.Contains(Render("?scope=Bad"), "Bad scope"))
}

func ExampleRender() {
	reset()
	print(Render(""))
	// Output:
	// # Affinity, generation 1
	// A web of affinity, not trust. People declare how they feel about each other, from -100 to 100, and only what is mutual counts: a one-sided crush moves nothing, a negative weight keeps somebody away.
	//
	// | state | rows stored | snapshots | successor | heir |
	// | --- | --- | --- | --- | --- |
	// | live | 0 | 0 | none | none |
	//
	// ## Read it from your realm
	// ```go
	// r := affinity.Reader() // affinity.Reader, read-only
	// r.Suggest("", addr, 5)   // people addr may like
	// r.Matches("", addr)      // addr's matches
	// ```
	// ## Build on it
	// - **Follow**: attach your own graph to `Reader()` with a scope prefix; you inherit every edge as it is written.
	// - **Snapshot**: `Snapshot()` pins the graph, `SnapshotReader(id)` reads the pin.
	// - **Extend**: a successor registered by the owner writes base edges here for its users, and adds what this generation lacks.
	// ## Take part
	// [Declare an affinity](/r/moul/affinity/v1$help&func=Set&scope=&to=&weight=50) · [Propose a match](/r/moul/affinity/v1$help&func=Propose&scope=&to=) · [Refresh my cluster](/r/moul/affinity/v1$help&func=Refresh&scope=)
	//
	// Look somebody up by appending `:<address>` to this page, and `?scope=<scope>` for a scope other than the global one.
}

func ExampleRender_address() {
	reset()
	g.Set("", alice, bob, 80, 10)
	g.Set("", bob, alice, 70, 11)
	g.Set("", bob, carol, 90, 12)
	g.Set("", carol, bob, 90, 13)
	print(Render(alice.String()))
	// Output:
	// # Affinity of `g1v9kxjc…40gh`
	// Scope `global` · cluster `g1v9kxjc…40gh`
	//
	// ## People you may like
	// | who | score | via mutual friends |
	// | --- | --- | --- |
	// | `g1vdshym…sz94` | 63 | 1 |
	//
	// ## Matches
	// *No match yet. Propose to somebody you share a mutual affinity with.*
	//
	// ## Declared
	// | for | weight | mutual | since block |
	// | --- | --- | --- | --- |
	// | `g1vfhkyh…vdhu` | 80 | 70 | 10 |
	//
	// ## Declared about them
	// | by | weight |
	// | --- | --- |
	// | `g1vfhkyh…vdhu` | 70 |
}
