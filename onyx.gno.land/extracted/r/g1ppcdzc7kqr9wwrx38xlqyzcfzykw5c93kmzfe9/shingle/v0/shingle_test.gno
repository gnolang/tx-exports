package shingle

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	op       address = "g1ppcdzc7kqr9wwrx38xlqyzcfzykw5c93kmzfe9"
	alice            = testutils.TestAddress("alice")
	bob              = testutils.TestAddress("bob")
	goodSpec         = "menu\tread\tMenu\t-\tShow the menu.\norder\twrite\tOrder\titem:string\tOrder one item."
)

func alicePath(name string) string {
	return "gno.land/r/" + alice.String() + "/" + name
}

// resetCaps clears the daily caps so unit tests are not limited by requests
// made in earlier tests. The caps themselves are tested in
// z_daily_cap_filetest and z_operator_cap_filetest. (SetRealm must stay in
// the calling test's frame, so it is not folded in here.)
func resetCaps() {
	reqCount, opCount = 0, 0
}

// draftFor runs request -> claim -> complete for p as the operator.
// SetRealm only affects calls made from the frame that set it.
func draftFor(cur realm, p string) uint64 {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	ClaimTask(cross(cur), id)
	CompleteDraft(cross(cur), id, "Demo", "A demo realm.", goodSpec)
	return id
}

// ---- roles ----

func TestOperatorDefault(t *testing.T) {
	uassert.Equal(t, op, Operator())
}

func TestDeployerConst(t *testing.T) {
	uassert.Equal(t, op, Deployer())
}

func TestSetOperatorRefusesNonDeployer(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: deployer only", func() { SetOperator(cross(cur), alice) })
}

func TestSetOperatorRefusesInvalidAddress(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: invalid address", func() { SetOperator(cross(cur), address("g1nope")) })
}

// R1 #1: the operator cannot rotate itself (or lock out the deployer); the
// deployer can always take the role back.
func TestSetOperatorOnlyDeployerRotates(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	SetOperator(cross(cur), bob)
	uassert.Equal(t, bob, Operator())
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "shingle: deployer only", func() { SetOperator(cross(cur), alice) })
	uassert.AbortsWithMessage(t, cur, "shingle: deployer only", func() { SetOperator(cross(cur), bob) })
	uassert.Equal(t, bob, Operator())
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	SetOperator(cross(cur), op)
	uassert.Equal(t, op, Operator())
	uassert.Equal(t, op, Deployer())
}

// ---- operator-only entry points ----

func TestNonOperatorRefused(cur realm, t *testing.T) {
	p := alicePath("nonop")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { RequestDraft(cross(cur), alicePath("x")) })
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { ClaimTask(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { CompleteDraft(cross(cur), id, "n", "d", goodSpec) })
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { FailTask(cross(cur), id, "r") })
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	CancelTask(cross(cur), id)
}

// ---- path validation ----

// R1 #8: segments must match [a-z][a-z0-9]*([_-][a-z0-9]+)*, at least 2
// after gno.land/r/, no ".".
func TestValidatePath(t *testing.T) {
	var c realm
	ok := []string{
		"gno.land/r/gnoland/wugnot", "gno.land/r/a-b_c/e9", "gno.land/r/demo/b_c",
		"gno.land/r/nym-tavernfan001/x", "gno.land/r/gnoland/boards2/v1", alicePath("tavern"),
		"gno.land/r/a/" + strings.Repeat("a", 187),
	}
	for _, p := range ok {
		uassert.NotPanics(t, c, func() { validatePath(p) }, p)
	}
	const (
		prefix = "shingle: realm path must start with gno.land/r/"
		short  = "shingle: realm path needs at least 2 segments after gno.land/r/"
		seg    = "shingle: realm path has an invalid segment"
	)
	bad := map[string]string{
		"gno.land/p/nt/avl/v0":                      prefix,
		"r/gnoland/wugnot":                          prefix,
		"gno.land/r/a/" + strings.Repeat("a", 188):  "shingle: realm path longer than 200 bytes",
		"gno.land/r/x":                              short,
		"gno.land/r/" + alice.String():              short,
		"gno.land/r/":                               short,
		"gno.land/r/" + alice.String() + "/../../x": seg,
		"gno.land/r/gnoland/./wugnot":               seg,
		"gno.land/r/a-b_c.d/e9":                     seg,
		"gno.land/r/Gnoland/wugnot":                 seg,
		"gno.land/r/gnoland/wugnot?x":               seg,
		"gno.land/r/gnoland wugnot/x":               seg,
		"gno.land/r/gnoland//wugnot":                seg,
		"gno.land/r/gnoland/wugnot/":                seg,
		"gno.land/r/9lives/x":                       seg,
		"gno.land/r/_x/y":                           seg,
		"gno.land/r/x_/y":                           seg,
		"gno.land/r/a__b/y":                         seg,
		"gno.land/r/a-_b/y":                         seg,
		"gno.land/r/gnoland/wugnot$help":            seg,
		"gno.land/r/gnoland/wugnot:x":               seg,
	}
	for p, msg := range bad {
		uassert.PanicsWithMessage(t, c, msg, func() { validatePath(p) }, p)
	}
}

func TestRequestDraftRefusesBadPath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: realm path has an invalid segment", func() { RequestDraft(cross(cur), "gno.land/r/x/") })
	uassert.AbortsWithMessage(t, cur, "shingle: realm path has an invalid segment", func() {
		RequestDraft(cross(cur), "gno.land/r/"+alice.String()+"/../../x")
	})
}

func TestPathOwner(t *testing.T) {
	a, ok := pathOwner(alicePath("demo"))
	uassert.True(t, ok)
	uassert.Equal(t, alice, a)
	a, ok = pathOwner("gno.land/r/" + op.String())
	uassert.True(t, ok)
	uassert.Equal(t, op, a)
	_, ok = pathOwner("gno.land/r/gnoland/wugnot")
	uassert.False(t, ok)
	_, ok = pathOwner("gno.land/r/nym-tavernfan001/x")
	uassert.False(t, ok)
	_, ok = pathOwner("gno.land/r/g1notanaddress/x")
	uassert.False(t, ok)
	// one character changed: bad checksum
	s := alice.String()
	_, ok = pathOwner("gno.land/r/" + s[:len(s)-1] + "q/x")
	uassert.False(t, ok)
}

// ---- request / claim / complete / fail / cancel ----

func TestRequestDraftDuplicateReturnsSameID(cur realm, t *testing.T) {
	p := alicePath("dup")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id1 := RequestDraft(cross(cur), p)
	id2 := RequestDraft(cross(cur), p)
	uassert.Equal(t, id1, id2)
	ClaimTask(cross(cur), id1)
	id3 := RequestDraft(cross(cur), p)
	uassert.Equal(t, id1, id3, "still open while WORKING")
	FailTask(cross(cur), id1, "model down")
	id4 := RequestDraft(cross(cur), p)
	uassert.NotEqual(t, id1, id4, "terminal task -> new task")
	CancelTask(cross(cur), id4)
}

func TestFullDraftFlow(cur realm, t *testing.T) {
	p := alicePath("flow")
	id := draftFor(cur, p)
	uassert.Equal(t, "draft", CardStatus(p))
	uassert.True(t, strings.Contains(CardJSON(p), `"realmPath":"`+p+`"`))
	uassert.True(t, strings.Contains(TaskJSON(id), `"state":"TASK_STATE_COMPLETED","result":"`+p+`"`))
	e := getEntry(p)
	uassert.Equal(t, id, e.TaskID)
	uassert.True(t, strings.Contains(renderEntry(p), "**DRAFT**"))
}

func TestCompleteDraftRequiresWorking(cur realm, t *testing.T) {
	p := alicePath("notworking")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	uassert.AbortsWithMessage(t, cur, "illegal transition TASK_STATE_SUBMITTED -> TASK_STATE_COMPLETED", func() {
		CompleteDraft(cross(cur), id, "n", "d", goodSpec)
	})
	uassert.Equal(t, "", CardStatus(p))
	CancelTask(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "illegal transition TASK_STATE_CANCELED -> TASK_STATE_WORKING", func() { ClaimTask(cross(cur), id) })
}

func TestIllegalTransitions(cur realm, t *testing.T) {
	p := alicePath("illegal")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	uassert.AbortsWithMessage(t, cur, "illegal transition TASK_STATE_SUBMITTED -> TASK_STATE_FAILED", func() { FailTask(cross(cur), id, "x") })
	ClaimTask(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "illegal transition TASK_STATE_WORKING -> TASK_STATE_WORKING", func() { ClaimTask(cross(cur), id) })
	FailTask(cross(cur), id, "bad source")
	uassert.True(t, strings.Contains(TaskJSON(id), `"reason":"bad source"`))
	uassert.AbortsWithMessage(t, cur, "illegal transition TASK_STATE_FAILED -> TASK_STATE_CANCELED", func() { CancelTask(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, "shingle: task 999999 not found", func() { ClaimTask(cross(cur), 999999) })
	uassert.AbortsWithMessage(t, cur, "shingle: task 999999 not found", func() { CompleteDraft(cross(cur), 999999, "n", "d", goodSpec) })
}

func TestFailTaskReasonCap(cur realm, t *testing.T) {
	p := alicePath("reason")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	ClaimTask(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "shingle: reason longer than 200 bytes", func() { FailTask(cross(cur), id, strings.Repeat("r", 201)) })
	FailTask(cross(cur), id, strings.Repeat("r", 200))
}

// R1 #5: CancelTask follows the current operator, not the task's owner.
func TestCancelTaskOperatorOnly(cur realm, t *testing.T) {
	p := alicePath("cancel")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { CancelTask(cross(cur), id) })

	// rotate: the old operator (the task's owner) is refused, the new one works
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	SetOperator(cross(cur), bob)
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { CancelTask(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	CancelTask(cross(cur), id)
	uassert.True(t, strings.Contains(TaskJSON(id), `"state":"TASK_STATE_CANCELED","result":"","reason":"canceled by operator"`), TaskJSON(id))

	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	SetOperator(cross(cur), op)
}

// ---- approve / replace ----

func TestApprove(cur realm, t *testing.T) {
	p := alicePath("approve")
	draftFor(cur, p)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "shingle: only the address in the realm path can do this", func() { Approve(cross(cur), p) })
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: only the address in the realm path can do this", func() { Approve(cross(cur), p) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Approve(cross(cur), p)
	uassert.Equal(t, "approved", CardStatus(p))
	e := getEntry(p)
	uassert.Equal(t, alice, e.ApprovedBy)
	uassert.True(t, strings.Contains(renderEntry(p), "**APPROVED**"))
	uassert.AbortsWithMessage(t, cur, "shingle: no draft to approve", func() { Approve(cross(cur), p) })
}

func TestApproveWithoutDraft(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: no draft to approve", func() { Approve(cross(cur), alicePath("nothing")) })
}

func TestApproveNamespacedRefused(cur realm, t *testing.T) {
	p := "gno.land/r/gnoland/wugnot"
	draftFor(cur, p)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: namespaced realms cannot be approved by draft", func() { Approve(cross(cur), p) })
	uassert.AbortsWithMessage(t, cur, "shingle: namespaced realms cannot be approved by draft", func() {
		Replace(cross(cur), p, "n", "d", goodSpec)
	})
	uassert.Equal(t, "draft", CardStatus(p))
}

func TestApproveRefusesBadPath(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: realm path must start with gno.land/r/", func() { Approve(cross(cur), "gno.land/p/x") })
}

func TestCompleteDraftRefusesApproved(cur realm, t *testing.T) {
	p := alicePath("locked")
	testing.SetRealm(testing.NewUserRealm(alice))
	Replace(cross(cur), p, "Mine", "My own card.", goodSpec)
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: already approved", func() { RequestDraft(cross(cur), p) })

	// A task opened before the approval cannot overwrite it either.
	p2 := alicePath("race")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p2)
	ClaimTask(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(alice))
	Replace(cross(cur), p2, "Mine", "My own card.", goodSpec)
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	uassert.AbortsWithMessage(t, cur, "shingle: already approved", func() {
		CompleteDraft(cross(cur), id, "n", "d", goodSpec)
	})
	uassert.Equal(t, "Mine", getEntry(p2).Name)
	FailTask(cross(cur), id, "already approved")
}

func TestReplace(cur realm, t *testing.T) {
	p := alicePath("replace")
	d0, a0 := nDraft, nApproved
	draftFor(cur, p)
	uassert.Equal(t, d0+1, nDraft)
	uassert.Equal(t, a0, nApproved)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "shingle: only the address in the realm path can do this", func() {
		Replace(cross(cur), p, "n", "d", goodSpec)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	Replace(cross(cur), p, "Alice's", "Written by the author.", "menu\tread\tMenu\t-\tShow it.")
	e := getEntry(p)
	uassert.Equal(t, "approved", e.Status)
	uassert.Equal(t, alice, e.ApprovedBy)
	uassert.Equal(t, uint64(0), e.TaskID)
	uassert.True(t, strings.Contains(CardJSON(p), `"name":"Alice's"`))
	uassert.Equal(t, d0, nDraft, "draft -> approved")
	uassert.Equal(t, a0+1, nApproved, "draft -> approved")
	// replace again: counts do not move
	Replace(cross(cur), p, "Alice v2", "Second.", "menu\tread\tMenu\t-\tShow it.")
	uassert.Equal(t, "Alice v2", getEntry(p).Name)
	uassert.Equal(t, d0, nDraft)
	uassert.Equal(t, a0+1, nApproved)
	// a fresh Replace with no prior entry adds one approved card
	Replace(cross(cur), alicePath("replace-new"), "New", "d", goodSpec)
	uassert.Equal(t, d0, nDraft)
	uassert.Equal(t, a0+2, nApproved)
}

// ---- spec parsing ----

func TestBuildCardSpec(t *testing.T) {
	c := buildCard("gno.land/r/x/y", "N", "D", goodSpec+"\n")
	sk := c.Skills()
	urequire.Equal(t, 2, len(sk))
	uassert.Equal(t, "menu", sk[0].ID)
	uassert.Equal(t, "Menu", sk[0].Function)
	uassert.Equal(t, 0, len(sk[0].Params))
	uassert.Equal(t, "write", string(sk[1].Kind))
	uassert.Equal(t, "item", sk[1].Params[0].Name)
	uassert.Equal(t, "string", sk[1].Params[0].Type)
	uassert.Equal(t, "https://shingle-tavern.fly.dev", c.InterfaceURL())
}

func TestBuildCardSpecErrors(t *testing.T) {
	var c realm
	many := strings.Repeat("a\tread\tA\t-\td\n", 33)
	uassert.PanicsWithMessage(t, c, "shingle: spec has more than 32 lines", func() { buildCard("gno.land/r/x/y", "N", "D", many) })
	big := strings.Repeat("x", 4097)
	uassert.PanicsWithMessage(t, c, "shingle: spec longer than 4096 bytes", func() { buildCard("gno.land/r/x/y", "N", "D", big) })
	uassert.PanicsWithMessage(t, c, "shingle: spec line 1 must have 5 tab-separated fields", func() { buildCard("gno.land/r/x/y", "N", "D", "a\tread\tA\t-") })
	uassert.PanicsWithMessage(t, c, "shingle: spec line 2 must have 5 tab-separated fields", func() {
		buildCard("gno.land/r/x/y", "N", "D", "a\tread\tA\t-\td\nb\tread\tB\t-\td\textra")
	})
	uassert.PanicsWithMessage(t, c, "shingle: spec line 1 must have 5 tab-separated fields", func() { buildCard("gno.land/r/x/y", "N", "D", "") })
	uassert.PanicsWithMessage(t, c, `shingle: spec line 1 has a bad param "item"`, func() { buildCard("gno.land/r/x/y", "N", "D", "a\twrite\tA\titem\td") })
	uassert.PanicsWithMessage(t, c, `shingle: spec line 1 has a bad param ":string"`, func() { buildCard("gno.land/r/x/y", "N", "D", "a\twrite\tA\t:string\td") })
	// package validation surfaces
	uassert.PanicsWithMessage(t, c, "shingle: skill kind must be read or write", func() { buildCard("gno.land/r/x/y", "N", "D", "a\tadmin\tA\t-\td") })
	uassert.PanicsWithMessage(t, c, "shingle: skill id is required", func() { buildCard("gno.land/r/x/y", "N", "D", "\tread\tA\t-\td") })
	uassert.PanicsWithMessage(t, c, "shingle: skill name required", func() { buildCard("gno.land/r/x/y", "N", "D", "a\tread\t\t-\td") })
	uassert.PanicsWithMessage(t, c, `shingle: duplicate skill id "a"`, func() { buildCard("gno.land/r/x/y", "N", "D", "a\tread\tA\t-\td\na\tread\tB\t-\td") })
	uassert.PanicsWithMessage(t, c, "shingle: skill description longer than 300 bytes", func() {
		buildCard("gno.land/r/x/y", "N", "D", "a\tread\tA\t-\t"+strings.Repeat("d", 301))
	})
	uassert.PanicsWithMessage(t, c, "shingle: card name is required", func() { buildCard("gno.land/r/x/y", "", "D", goodSpec) })
	uassert.PanicsWithMessage(t, c, "shingle: skill description is required", func() { buildCard("gno.land/r/x/y", "N", "D", "a\tread\tA\t-\t") })
	// exactly 32 lines is fine
	var lines []string
	for i := 0; i < 32; i++ {
		lines = append(lines, "s"+strconv.Itoa(i)+"\tread\tF\t-\td")
	}
	uassert.NotPanics(t, c, func() { buildCard("gno.land/r/x/y", "N", "D", strings.Join(lines, "\n")) })
}

func TestCompleteDraftBadSpecLeavesTaskWorking(cur realm, t *testing.T) {
	p := alicePath("badspec")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	ClaimTask(cross(cur), id)
	uassert.AbortsWithMessage(t, cur, "shingle: spec line 1 must have 5 tab-separated fields", func() {
		CompleteDraft(cross(cur), id, "n", "d", "nope")
	})
	uassert.True(t, strings.Contains(TaskJSON(id), `"state":"TASK_STATE_WORKING"`))
	FailTask(cross(cur), id, "bad spec")
}

// ---- read-only ----

func TestReadOnlyEmpty(t *testing.T) {
	uassert.Equal(t, "", CardJSON("gno.land/r/none/here"))
	uassert.Equal(t, "", CardStatus("gno.land/r/none/here"))
	uassert.Equal(t, "", TaskJSON(424242))
}

func TestListTasksJSON(cur realm, t *testing.T) {
	uassert.Equal(t, "[]", ListTasksJSON(0, 0))
	p := alicePath("list")
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), p)
	out := ListTasksJSON(0, 1)
	uassert.True(t, strings.HasPrefix(out, `[{"id":`+strconv.FormatUint(id, 10)+`,`), out)
	uassert.True(t, strings.HasSuffix(out, "}]"))
	CancelTask(cross(cur), id)
}

func TestStatsShape(t *testing.T) {
	s := Stats()
	uassert.True(t, strings.HasPrefix(s, `{"drafts":`), s)
	uassert.True(t, strings.Contains(s, `,"requestsToday":`), s)
	uassert.True(t, strings.Contains(s, `,"operatorWritesToday":`), s)
	uassert.True(t, strings.Contains(s, `"TASK_STATE_REJECTED":0}}`), s)
}

// R1 #6: counters from an earlier day read as 0 (same-day guard).
func TestStatsSameDayGuard(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), alicePath("guard"))
	uassert.Equal(t, 1, requestsToday())
	uassert.Equal(t, 1, operatorWritesToday())
	uassert.True(t, strings.Contains(Stats(), `"requestsToday":1,"operatorWritesToday":1,`), Stats())
	reqDay--
	opDay--
	uassert.Equal(t, 0, requestsToday())
	uassert.Equal(t, 0, operatorWritesToday())
	uassert.True(t, strings.Contains(Stats(), `"requestsToday":0,"operatorWritesToday":0,`), Stats())
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	CancelTask(cross(cur), id)
}

// R1 #7: one route format, and Render never trusts the route.
func TestRenderRoutes(cur realm, t *testing.T) {
	p := "gno.land/r/gnoland/routes"
	draftFor(cur, p)
	uassert.True(t, strings.Contains(Render("r/gnoland/routes"), "**DRAFT**"))
	uassert.True(t, strings.Contains(Render("r/gnoland/routes?x=1"), "**DRAFT**"))
	uassert.Equal(t, CardJSON(p), Render("card/gnoland/routes"))
	uassert.True(t, strings.Contains(Render(""), "(/r/"+op.String()+"/shingle/v0:r/gnoland/routes)"), Render(""))
	uassert.False(t, strings.Contains(Render(""), ":r/r/"))
	// the old doubled form is a different (empty) path now
	uassert.True(t, strings.HasPrefix(Render("r/r/gnoland/routes"), "# No card yet"))
	for _, evil := range []string{
		"gnoland/../gnoland/routes", "[x](javascript:alert(1))", "gnoland/routes)<b>", "x", "",
		"gnoland/routes/../../" + strings.Repeat("a", 300),
	} {
		uassert.Equal(t, notFound, Render("r/"+evil), evil)
		uassert.Equal(t, "", Render("card/"+evil), evil)
	}
}

// ---- storage (R1 #4) ----

// Entries keep only their source; JSON and sign are rebuilt on read and
// match what the package builds from the same source.
func TestEntryBuiltOnRead(cur realm, t *testing.T) {
	p := alicePath("onread")
	draftFor(cur, p)
	e := getEntry(p)
	uassert.Equal(t, goodSpec, e.SkillsSpec)
	want := buildCard(p, "Demo", "A demo realm.", goodSpec)
	uassert.Equal(t, want.JSON(), CardJSON(p))
	uassert.True(t, strings.HasPrefix(renderEntry(p), want.Sign("DRAFT")))
}

func TestOwnCardCached(t *testing.T) {
	uassert.Equal(t, card.JSON(), cardJSON)
	uassert.Equal(t, card.Sign("VERIFIED"), cardSign)
	uassert.Equal(t, cardJSON, Render("agent-card"))
}

func TestSpecCapExact(t *testing.T) {
	var c realm
	line := "a\tread\tA\t-\t"
	spec := line + strings.Repeat("d", 300)
	for len(spec) < 4096 {
		spec += "\n"
	}
	uassert.NotPanics(t, c, func() { buildCard("gno.land/r/x/y", "N", "D", spec) })
	uassert.PanicsWithMessage(t, c, "shingle: spec longer than 4096 bytes", func() { buildCard("gno.land/r/x/y", "N", "D", spec+"\n") })
}

// ---- reject (R1 #10) ----

func TestRejectTask(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	a := RequestDraft(cross(cur), alicePath("rej-a"))
	b := RequestDraft(cross(cur), alicePath("rej-b"))
	ClaimTask(cross(cur), b)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { RejectTask(cross(cur), a, "no") })

	testing.SetRealm(testing.NewUserRealm(op))
	uassert.AbortsWithMessage(t, cur, "shingle: reason longer than 200 bytes", func() {
		RejectTask(cross(cur), a, strings.Repeat("r", 201))
	})
	RejectTask(cross(cur), a, "not a realm")
	RejectTask(cross(cur), b, "source too large")
	uassert.True(t, strings.Contains(TaskJSON(a), `"state":"TASK_STATE_REJECTED","result":"","reason":"not a realm"`), TaskJSON(a))
	uassert.True(t, strings.Contains(TaskJSON(b), `"state":"TASK_STATE_REJECTED","result":"","reason":"source too large"`), TaskJSON(b))

	const notRejectable = "shingle: only a SUBMITTED or WORKING task can be rejected"
	uassert.AbortsWithMessage(t, cur, notRejectable, func() { RejectTask(cross(cur), a, "again") })
	c := draftFor(cur, alicePath("rej-c"))
	testing.SetRealm(testing.NewUserRealm(op))
	uassert.AbortsWithMessage(t, cur, notRejectable, func() { RejectTask(cross(cur), c, "late") })
	uassert.AbortsWithMessage(t, cur, "shingle: task 999999 not found", func() { RejectTask(cross(cur), 999999, "x") })
}

// ---- openBy (R1 #11) ----

// Every terminal transition frees the path: openBy has no entry left and a
// new request gets a new id.
func TestOpenByClearedOnTerminal(cur realm, t *testing.T) {
	end := map[string]func(id uint64){
		"complete": func(id uint64) {
			ClaimTask(cross(cur), id)
			CompleteDraft(cross(cur), id, "n", "d", goodSpec)
		},
		"fail": func(id uint64) {
			ClaimTask(cross(cur), id)
			FailTask(cross(cur), id, "x")
		},
		"cancel": func(id uint64) { CancelTask(cross(cur), id) },
		"reject": func(id uint64) { RejectTask(cross(cur), id, "x") },
	}
	for name, f := range end {
		p := alicePath("open-" + name)
		testing.SetRealm(testing.NewUserRealm(op))
		resetCaps()
		id := RequestDraft(cross(cur), p)
		uassert.True(t, openBy.Get(p) != nil, name)
		f(id)
		uassert.True(t, openBy.Get(p) == nil, name+" left openBy set")
		if name != "complete" {
			again := RequestDraft(cross(cur), p)
			uassert.NotEqual(t, id, again, name)
			CancelTask(cross(cur), again)
			uassert.True(t, openBy.Get(p) == nil, name)
		}
	}
}

// ---- recent signs (R1 #11) ----

func recentPaths() []string {
	var out []string
	recent.ReverseIterate("", "", func(_ string, v any) bool {
		out = append(out, v.(string))
		return false
	})
	return out
}

// newerThan reports whether path x is listed above path y in recent.
// (Unit tests share realm state but each restarts at height 123, so
// absolute positions are not stable across tests.)
func newerThan(x, y string) bool {
	got := recentPaths()
	return indexOf(got, x) >= 0 && indexOf(got, x) < indexOf(got, y)
}

func indexOf(ss []string, s string) int {
	for i, x := range ss {
		if x == s {
			return i
		}
	}
	return -1
}

// R1-fix2 #5: the cooldown runs from the last bump. A repeat Replace inside
// it keeps the original UpdatedHeight, so repeats cannot slide the window.
func TestReplaceRepeatDoesNotRebump(cur realm, t *testing.T) {
	a, b := alicePath("bump-a"), alicePath("bump-b")
	testing.SetRealm(testing.NewUserRealm(alice))
	Replace(cross(cur), a, "A", "a", goodSpec)
	h0 := getEntry(a).UpdatedHeight
	testing.SkipHeights(1)
	Replace(cross(cur), b, "B", "b", goodSpec)
	uassert.Equal(t, h0+1, getEntry(b).UpdatedHeight)
	testing.SkipHeights(99)                     // 100 blocks after a's first Replace
	Replace(cross(cur), b, "B2", "b", goodSpec) // b: 99 blocks, no bump
	uassert.Equal(t, h0+1, getEntry(b).UpdatedHeight, "repeat keeps the bump height")
	uassert.Equal(t, "B2", getEntry(b).Name, "the card itself is updated")
	Replace(cross(cur), a, "A2", "a", goodSpec) // a: 100 blocks, bumps
	uassert.Equal(t, h0+100, getEntry(a).UpdatedHeight)
	uassert.True(t, newerThan(a, b), "a (100 blocks) must bump above b (99 blocks)")
	testing.SkipHeights(1)
	Replace(cross(cur), b, "B3", "b", goodSpec) // b: 100 blocks since its last bump (not since B2)
	uassert.Equal(t, h0+101, getEntry(b).UpdatedHeight)
	uassert.True(t, newerThan(b, a), "b bumps 100 blocks after its last bump")
	testing.SkipHeights(1)
	Replace(cross(cur), a, "A3", "a", goodSpec) // a: 1 block since its bump
	uassert.True(t, newerThan(b, a), "a must not re-bump")
	uassert.Equal(t, h0+100, getEntry(a).UpdatedHeight)
	uassert.Equal(t, "A3", getEntry(a).Name, "the card itself is updated")

	// de-duplicated: each path appears once, and recent matches recentAt
	seen := map[string]bool{}
	for _, p := range recentPaths() {
		uassert.False(t, seen[p], "duplicate "+p)
		seen[p] = true
	}
	uassert.Equal(t, len(seen), recentAt.Size())
	uassert.Equal(t, drafts.Size(), recent.Size())
}

// A Replace by the owner after an operator draft or an approval always
// bumps (only a repeat Replace is held back).
func TestReplaceAfterDraftBumps(cur realm, t *testing.T) {
	a, b := alicePath("bump-c"), alicePath("bump-d")
	draftFor(cur, a)
	testing.SkipHeights(1)
	draftFor(cur, b)
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Replace(cross(cur), a, "A", "a", goodSpec)
	uassert.True(t, newerThan(a, b), "owner Replace after a draft must bump")
	testing.SkipHeights(1)
	Approve(cross(cur), b)
	uassert.True(t, newerThan(b, a), "Approve must bump")
}

// ---- own card (R1 #12) ----

// draft_card runs through Shingle's operator, so it is tagged "operator" and
// says so; approve_draft and replace_card stay user-signed writes.
func TestOwnCardDraftSkillIsOperator(t *testing.T) {
	for _, sk := range card.Skills() {
		isOp := indexOf(sk.Tags, "operator") >= 0
		switch sk.ID {
		case "draft_card":
			uassert.True(t, isOp, strings.Join(sk.Tags, ","))
			uassert.True(t, strings.Contains(sk.Description, "signed by Shingle's operator key"), sk.Description)
			uassert.True(t, strings.Contains(sk.Description, "A2A endpoint"), sk.Description)
		case "approve_draft", "replace_card":
			uassert.False(t, isOp, sk.ID)
			uassert.Equal(t, "write", string(sk.Kind), sk.ID)
		}
	}
	uassert.True(t, strings.Contains(cardJSON, `"id":"draft_card","name":"Draft a card"`))
	uassert.True(t, strings.Contains(cardJSON, `"tags":["operator","write","gno"]`))
}

// ---- re-draft (R1 #14) ----

// A second draft for a path that already has one replaces it: the draft
// count and the recent list do not grow, and the entry points to the new task.
func TestRedraftExistingDraft(cur realm, t *testing.T) {
	p := alicePath("redraft")
	first := draftFor(cur, p)
	drafts0, recent0, recentAt0 := nDraft, recent.Size(), recentAt.Size()
	testing.SkipHeights(1)
	second := draftFor(cur, p)
	uassert.NotEqual(t, first, second)
	uassert.Equal(t, drafts0, nDraft)
	uassert.Equal(t, recent0, recent.Size())
	uassert.Equal(t, recentAt0, recentAt.Size())
	uassert.Equal(t, second, getEntry(p).TaskID)
	uassert.Equal(t, "draft", CardStatus(p))
	n := 0
	for _, x := range recentPaths() {
		if x == p {
			n++
		}
	}
	uassert.Equal(t, 1, n)
	uassert.True(t, strings.Contains(renderEntry(p), "from task "+strconv.FormatUint(second, 10)+","))
}

// ---- counters (R1-fix2 #2) ----

// Refused operator calls leave reqCount and opCount where they were: the
// counters move only after every check has passed. (Unit tests keep state
// after an abort, unlike a reverted tx, so this checks the guard order.)
func TestRefusedCallsDoNotCount(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	resetCaps()
	id := RequestDraft(cross(cur), alicePath("count"))
	uassert.Equal(t, 1, reqCount, "a passing call counts")
	uassert.Equal(t, 1, opCount, "a passing call counts")

	refused := map[string]func(){
		"shingle: realm path has an invalid segment":                   func() { RequestDraft(cross(cur), "gno.land/r/x/") },
		"shingle: task 999999 not found":                               func() { ClaimTask(cross(cur), 999999) },
		"shingle: spec line 1 must have 5 tab-separated fields":        func() { CompleteDraft(cross(cur), id, "n", "d", "nope") },
		"illegal transition TASK_STATE_SUBMITTED -> TASK_STATE_FAILED": func() { FailTask(cross(cur), id, "x") },
		"shingle: reason longer than 200 bytes":                        func() { RejectTask(cross(cur), id, strings.Repeat("r", 201)) },
	}
	for msg, f := range refused {
		uassert.AbortsWithMessage(t, cur, msg, f)
		uassert.Equal(t, 1, reqCount, msg)
		uassert.Equal(t, 1, opCount, msg)
	}

	// request cap reached: neither counter moves
	reqCount = maxDailyReqs
	uassert.AbortsWithMessage(t, cur, "shingle: daily request cap reached", func() { RequestDraft(cross(cur), alicePath("count2")) })
	uassert.Equal(t, maxDailyReqs, reqCount)
	uassert.Equal(t, 1, opCount)

	// operator cap reached
	opCount = maxDailyWrite
	uassert.AbortsWithMessage(t, cur, "shingle: daily operator write cap reached", func() { CancelTask(cross(cur), id) })
	uassert.Equal(t, maxDailyWrite, opCount)

	// a non-operator is refused before anything counts
	resetCaps()
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "shingle: operator only", func() { CancelTask(cross(cur), id) })
	uassert.Equal(t, 0, opCount)

	testing.SetRealm(testing.NewUserRealm(op))
	CancelTask(cross(cur), id)
	uassert.Equal(t, 1, opCount)
	uassert.Equal(t, 0, reqCount)
}

func TestDailyRequestCapIsFive(t *testing.T) {
	uassert.Equal(t, 5, maxDailyReqs)
}

// ---- truncation (R1-fix2 #6) ----

// The home page lists only the newest recentEntries (10) signs.
func TestRecentEntriesTruncated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SkipHeights(1000000) // above every entry earlier tests left behind
	for i := 0; i < recentEntries+2; i++ {
		testing.SkipHeights(1)
		Replace(cross(cur), alicePath("trunc"+strconv.Itoa(i)), "T", "t", goodSpec)
	}
	urequire.True(t, recent.Size() > recentEntries)
	home := renderHome()
	sec := home[strings.Index(home, "## Recent signs"):]
	sec = sec[:strings.Index(sec, "[Task board]")]
	uassert.Equal(t, recentEntries, strings.Count(sec, "\n- ["), sec)
	for i := 2; i < recentEntries+2; i++ {
		uassert.True(t, strings.Contains(sec, ":r/"+alice.String()+"/trunc"+strconv.Itoa(i)+")"), strconv.Itoa(i))
	}
	uassert.False(t, strings.Contains(sec, "/trunc0)"), "oldest must be cut")
	uassert.False(t, strings.Contains(sec, "/trunc1)"), "oldest must be cut")
}

// The task board shows only the newest boardTasks (50) tasks.
func TestBoardTasksTruncated(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(op))
	var ids []uint64
	for i := 0; i < boardTasks+1; i++ {
		resetCaps()
		id := RequestDraft(cross(cur), alicePath("board"+strconv.Itoa(i)))
		CancelTask(cross(cur), id)
		ids = append(ids, id)
	}
	board := renderTasks()
	uassert.Equal(t, boardTasks, strings.Count(board, "\n| ")-2, "header and separator rows excluded")
	newest := strconv.FormatUint(ids[len(ids)-1], 10)
	uassert.True(t, strings.Contains(board, "| --- |\n| "+newest+" | CANCELED |"), board[:200])
	uassert.False(t, strings.Contains(board, "/board0 |"), "oldest must be cut")
	uassert.True(t, strings.Contains(board, "/board1 |"))
}

// ---- cross-realm caller (R1-fix2 #6) ----

// A code realm, even one deployed under the path owner's namespace, has its
// own address and cannot approve or replace the owner's card.
func TestCodeRealmCannotApproveOthersPath(cur realm, t *testing.T) {
	p := alicePath("coderealm")
	draftFor(cur, p)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/" + alice.String() + "/evil"))
	const msg = "shingle: only the address in the realm path can do this"
	uassert.AbortsWithMessage(t, cur, msg, func() { Approve(cross(cur), p) })
	uassert.AbortsWithMessage(t, cur, msg, func() { Replace(cross(cur), p, "Evil", "e", goodSpec) })
	uassert.Equal(t, "draft", CardStatus(p))
	uassert.Equal(t, "Demo", getEntry(p).Name)
}
