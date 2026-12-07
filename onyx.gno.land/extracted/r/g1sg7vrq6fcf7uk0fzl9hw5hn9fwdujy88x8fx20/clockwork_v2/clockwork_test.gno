package clockwork_v2

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const (
	reviewStates      = "draft, review, published*, dropped*"
	reviewTransitions = "submit: draft > review; publish: review > published @owner; drop: review > dropped"
)

// newReview declares a review workflow and starts one instance with bob as
// participant. Call it right after testing.SetRealm(testing.NewUserRealm(alice)):
// SetRealm applies to the frame that calls it, so tests call it themselves.
func newReview(cur realm) string {
	wfID := CreateWorkflow(cross(cur), "Article review", reviewStates, reviewTransitions)
	return StartInstance(cross(cur), wfID, bob.String())
}

func TestSeededHandshake(t *testing.T) {
	urequire.True(t, WorkflowCount() >= 1)
	state, version, flagged := InstanceState("0000001")
	uassert.Equal(t, "proposed", state)
	uassert.Equal(t, 0, version)
	uassert.False(t, flagged)
	uassert.True(t, strings.Contains(Render("w/0000001"), "## Handshake"))
}

func TestCreateWorkflow(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	before := WorkflowCount()
	id := CreateWorkflow(cross(cur), "Article review", reviewStates, reviewTransitions)
	uassert.Equal(t, before+1, WorkflowCount())

	page := Render("w/" + id)
	uassert.True(t, strings.Contains(page, "## Article review"))
	uassert.True(t, strings.Contains(page, "Declared by "+alice.String()))
}

func TestCreateWorkflowRejectsBadSpec(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, `unknown state "nowhere"`, func() {
		CreateWorkflow(cross(cur), "Broken", "a, b", "go: a > nowhere")
	})
	uassert.AbortsContains(t, cur, "spec longer than", func() {
		CreateWorkflow(cross(cur), "Huge", strings.Repeat("x,", 600), "")
	})
}

func TestStartInstanceWithParticipants(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wfID := CreateWorkflow(cross(cur), "Pair", "a, b*", "go: a > b")
	id := StartInstance(cross(cur), wfID, " "+bob.String()+" , "+carol.String()+" ")

	page := Render("i/" + id)
	uassert.True(t, strings.Contains(page, "Owner: "+alice.String()))
	uassert.True(t, strings.Contains(page, "Participants: "+bob.String()+", "+carol.String()))
}

func TestStartInstanceRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "clockwork: unknown workflow", func() {
		StartInstance(cross(cur), "zzzzzzz", "")
	})
	wfID := CreateWorkflow(cross(cur), "Pair", "a, b*", "go: a > b")
	uassert.AbortsContains(t, cur, "bad participant address", func() {
		StartInstance(cross(cur), wfID, "not-an-address")
	})
}

func TestTransitionHappyPath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "ok v1", Transition(cross(cur), id, "submit", 0))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, "ok v2", Transition(cross(cur), id, "publish", 1))

	state, version, flagged := InstanceState(id)
	uassert.Equal(t, "published", state)
	uassert.Equal(t, 2, version)
	uassert.False(t, flagged)
}

// T7 (a) on the realm: the second of two calls built on the same version
// does not move the instance; it is stored flagged for review.
func TestConflictSameVersion(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, "ok v1", Transition(cross(cur), id, "submit", 0))

	testing.SetRealm(testing.NewUserRealm(alice))
	res := Transition(cross(cur), id, "submit", 0)
	uassert.True(t, strings.HasPrefix(res, "conflict: "), res)

	state, version, flagged := InstanceState(id)
	uassert.Equal(t, "review", state)
	uassert.Equal(t, 1, version)
	uassert.True(t, flagged, "the flag was written, not rolled back")
}

// T7 (b) on the realm: a stale version after a successful move.
func TestConflictStaleVersion(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	Transition(cross(cur), id, "submit", 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	Transition(cross(cur), id, "publish", 1)

	testing.SetRealm(testing.NewUserRealm(bob))
	res := Transition(cross(cur), id, "drop", 1)
	uassert.Equal(t, "conflict: instance "+id+" needs review by its owner", res)
	state, _, flagged := InstanceState(id)
	uassert.Equal(t, "published", state)
	uassert.True(t, flagged)
}

// T7 (d) on the realm: a stranger is rejected and the transaction aborts.
func TestRoleRejected(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, "clockwork: caller lacks the required role", func() {
		Transition(cross(cur), id, "submit", 0)
	})
	// A stranger with a stale version cannot flag the instance either.
	uassert.AbortsWithMessage(t, cur, "clockwork: caller lacks the required role", func() {
		Transition(cross(cur), id, "submit", 9)
	})
	state, version, flagged := InstanceState(id)
	uassert.Equal(t, "draft", state)
	uassert.Equal(t, 0, version)
	uassert.False(t, flagged)
}

// T7 (e) on the realm: only the owner can resolve, by picking a branch.
func TestConflictNeedsReviewOwnerResolves(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(bob))
	Transition(cross(cur), id, "submit", 0)
	Transition(cross(cur), id, "drop", 0) // stale: flags the instance

	uassert.AbortsWithMessage(t, cur, "clockwork: instance needs review by its owner", func() {
		Transition(cross(cur), id, "drop", 1)
	})
	uassert.AbortsWithMessage(t, cur, "clockwork: only the instance owner can resolve", func() {
		Resolve(cross(cur), id, "drop", 1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.Equal(t, "ok v2", Resolve(cross(cur), id, "publish", 1))
	state, version, flagged := InstanceState(id)
	uassert.Equal(t, "published", state)
	uassert.Equal(t, 2, version)
	uassert.False(t, flagged)
}

func TestResolveRequiresReviewAndVersion(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "clockwork: instance is not in review", func() {
		Resolve(cross(cur), id, "", 0)
	})
	Transition(cross(cur), id, "submit", 4) // flags
	uassert.AbortsContains(t, cur, "clockwork: version conflict", func() {
		Resolve(cross(cur), id, "", 3)
	})
	uassert.Equal(t, "ok v1", Resolve(cross(cur), id, "", 0))
}

func TestTransitionRejectsBadArguments(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "clockwork: negative version", func() {
		Transition(cross(cur), id, "submit", -1)
	})
	uassert.AbortsWithMessage(t, cur, "clockwork: argument too long", func() {
		Transition(cross(cur), id, strings.Repeat("x", 65), 0)
	})
	uassert.AbortsWithMessage(t, cur, "clockwork: unknown instance", func() {
		Transition(cross(cur), "nope", "submit", 0)
	})
}

func TestCallerIsPreviousRealmNotOrigin(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := newReview(cur)
	// A contract calling us acts as itself: it is neither alice nor bob.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/someone/relay"))
	uassert.AbortsWithMessage(t, cur, "clockwork: caller lacks the required role", func() {
		Transition(cross(cur), id, "submit", 0)
	})
}

func TestRenderHome(t *testing.T) {
	page := Render("")
	uassert.True(t, strings.Contains(page, "# Clockwork"))
	uassert.True(t, strings.Contains(page, "/clockwork_v2:w/0000001)"))
	uassert.True(t, strings.Contains(page, "func=CreateWorkflow"))
	uassert.True(t, strings.Contains(page, "GNO Network General Public License v6"))
}

func TestRenderInstancePage(t *testing.T) {
	page := Render("i/0000001")
	uassert.True(t, strings.Contains(page, "State: **Proposed**"))
	uassert.True(t, strings.Contains(page, "$help&func=Transition&expectedVersion=0&instanceID=0000001&name=accept"), page)
	uassert.True(t, strings.Contains(page, "Built on [Gno.land](https://gno.land)"))
}

func TestRenderNeverPanicsOnBadPaths(t *testing.T) {
	uassert.True(t, strings.Contains(Render("i/9999999"), "# Unknown instance"))
	uassert.True(t, strings.Contains(Render("w/9999999"), "# Unknown workflow"))
	uassert.True(t, strings.Contains(Render("nothing/here"), "# Not found"))

	page := Render("i/[x](javascript:alert)")
	uassert.False(t, strings.Contains(page, "[x](javascript:alert)"), "path segment must be escaped")
}

func TestRenderEscapesUserNames(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateWorkflow(cross(cur), "**Free** [money](http://x)", "a, b*", "go: a > b")
	page := Render("w/" + id)
	uassert.False(t, strings.Contains(page, "[money](http://x)"))
	home := Render("")
	uassert.False(t, strings.Contains(home, "[money](http://x)"))
}

func TestRenderDiagramPages(t *testing.T) {
	wfPage := Render("w/0000001")
	uassert.True(t, strings.Contains(wfPage, "![state diagram](data:image/svg+xml;base64,"), "workflow page shows the diagram")

	inPage := Render("i/0000001")
	uassert.True(t, strings.Contains(inPage, "![state diagram](data:image/svg+xml;base64,"), "instance page shows the diagram")
	uassert.True(t, strings.Contains(inPage, "/clockwork_v2:i/0000001/svg)"), "instance page links the large diagram")

	big := Render("i/0000001/svg")
	uassert.True(t, strings.Contains(big, "# Handshake, instance 0000001"), big)
	uassert.True(t, strings.Contains(big, "![state diagram](data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(big, "Now in **proposed**, version 0."))

	uassert.True(t, strings.Contains(Render("i/9999999/svg"), "# Unknown instance"))
	uassert.False(t, strings.Contains(Render("i/[x](javascript:alert)/svg"), "[x](javascript:alert)"))
}

func TestRenderDiagramAfterTransition(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	wfID := CreateWorkflow(cross(cur), "Doc", "draft, review, done*", "submit: draft > review; publish: review > done @owner")
	id := StartInstance(cross(cur), wfID, "")
	before := Render("i/" + id + "/svg")
	Transition(cross(cur), id, "submit", 0)
	after := Render("i/" + id + "/svg")
	uassert.NotEqual(t, before, after, "the diagram follows the instance")
	uassert.True(t, strings.Contains(after, "Now in **review**, version 1."))
}

func TestRenderNoRelativeLinks(t *testing.T) {
	// gnoweb renders "(:...)" links as invalid; every page link must be absolute.
	for _, path := range []string{"", "w/0000001", "i/0000001", "i/0000001/svg", "i/9999999", "w/9999999", "nothing/here"} {
		page := Render(path)
		uassert.False(t, strings.Contains(page, "](:"), "relative link on page "+path)
	}
}

func TestRenderTryItBlock(t *testing.T) {
	page := Render("")
	try := strings.Index(page, "## Try it (2 minutes)")
	list := strings.Index(page, "## Started just now")
	wfs := strings.Index(page, "## Workflows")
	uassert.True(t, try > 0 && try < list && list < wfs, "try-it first, then the instance list, then workflows")
	uassert.True(t, strings.Contains(page, "func=StartInstance&participantsCSV=&workflowID=0000001"), page)
	uassert.True(t, strings.Contains(page, "https://faucet.gno.land"))
	uassert.False(t, strings.Contains(page, "owner wallet"))
}

func TestRenderStartedJustNowNewestFirst(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	id := StartInstance(cross(cur), "0000001", "")
	page := Render("")
	list := page[strings.Index(page, "## Started just now"):]
	first := list[strings.Index(list, "\n- ")+1:]
	first = first[:strings.Index(first, "\n")]
	uassert.True(t, strings.Contains(first, "/clockwork_v2:i/"+id+")"), first)
	uassert.True(t, strings.Contains(first, "started by "+shortAddr(bob)), first)

	inPage := Render("i/" + id)
	uassert.True(t, strings.Contains(inPage, "https://gnoscan.io/block/"), inPage)
	uassert.True(t, strings.Contains(inPage, "[Back to the list](/r/"), inPage)
}
