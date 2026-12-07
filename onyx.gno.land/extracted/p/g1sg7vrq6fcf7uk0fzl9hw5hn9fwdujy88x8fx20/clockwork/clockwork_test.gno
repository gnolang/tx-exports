package clockwork

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

var (
	alice = testutils.TestAddress("alice") // instance owner
	bob   = testutils.TestAddress("bob")   // participant
	carol = testutils.TestAddress("carol") // stranger
)

// handshake is the workflow used through most tests:
// proposed -> accepted -> done, or proposed -> rejected.
func handshake(t *testing.T) Workflow {
	w, err := NewWorkflow("hs", "Handshake", "proposed",
		[]State{
			{ID: "proposed", Label: "Proposed"},
			{ID: "accepted", Label: "Accepted"},
			{ID: "done", Label: "Done", Terminal: true},
			{ID: "rejected", Label: "Rejected", Terminal: true},
		},
		[]Transition{
			{Name: "accept", From: "proposed", To: "accepted", Role: RoleParticipant},
			{Name: "reject", From: "proposed", To: "rejected", Role: RoleParticipant},
			{Name: "complete", From: "accepted", To: "done", Role: RoleOwner},
		})
	urequire.NoError(t, err)
	return w
}

func startHandshake(t *testing.T, w Workflow) Instance {
	in, err := Start(w, "i1", alice, []address{bob}, 10)
	urequire.NoError(t, err)
	return in
}

// --- definitions ---

func TestNewWorkflowValid(t *testing.T) {
	w := handshake(t)
	uassert.Equal(t, 4, len(w.States))
	uassert.Equal(t, 3, len(w.Transitions))
	_, ok := w.TransitionByName("complete")
	uassert.True(t, ok)
}

func TestValidateUnknownState(t *testing.T) {
	_, err := NewWorkflow("x", "X", "a",
		[]State{{ID: "a", Label: "A"}},
		[]Transition{{Name: "go", From: "a", To: "nowhere", Role: RoleAny}})
	uassert.ErrorIs(t, err, ErrInvalidWorkflow)
	uassert.ErrorContains(t, err, `unknown state "nowhere"`)
}

func TestValidateDuplicateState(t *testing.T) {
	_, err := NewWorkflow("x", "X", "a",
		[]State{{ID: "a", Label: "A"}, {ID: "a", Label: "again"}}, nil)
	uassert.ErrorContains(t, err, `duplicate state "a"`)
}

func TestValidateDuplicateTransitionName(t *testing.T) {
	_, err := NewWorkflow("x", "X", "a",
		[]State{{ID: "a", Label: "A"}, {ID: "b", Label: "B"}},
		[]Transition{
			{Name: "go", From: "a", To: "b", Role: RoleAny},
			{Name: "go", From: "b", To: "a", Role: RoleAny},
		})
	uassert.ErrorContains(t, err, `duplicate transition "go"`)
}

func TestValidateNoInitialState(t *testing.T) {
	_, err := NewWorkflow("x", "X", "", []State{{ID: "a", Label: "A"}}, nil)
	uassert.ErrorContains(t, err, "no initial state")

	_, err = NewWorkflow("x", "X", "b", []State{{ID: "a", Label: "A"}}, nil)
	uassert.ErrorContains(t, err, `initial state "b" is not a state`)
}

func TestValidateUnknownRole(t *testing.T) {
	_, err := NewWorkflow("x", "X", "a",
		[]State{{ID: "a", Label: "A"}, {ID: "b", Label: "B"}},
		[]Transition{{Name: "go", From: "a", To: "b", Role: "admin"}})
	uassert.ErrorContains(t, err, `unknown role "admin"`)
}

func TestValidateTerminalStateHasNoExit(t *testing.T) {
	_, err := NewWorkflow("x", "X", "a",
		[]State{{ID: "a", Label: "A"}, {ID: "end", Label: "End", Terminal: true}},
		[]Transition{
			{Name: "finish", From: "a", To: "end", Role: RoleAny},
			{Name: "reopen", From: "end", To: "a", Role: RoleAny},
		})
	uassert.ErrorContains(t, err, `"reopen" leaves terminal state "end"`)
}

func TestValidateRejectsBadIDsAndLabels(t *testing.T) {
	_, err := NewWorkflow("x", "X", "Draft", []State{{ID: "Draft", Label: "Draft"}}, nil)
	uassert.ErrorContains(t, err, "use a-z, 0-9, _ and - only", "upper case id")

	_, err = NewWorkflow("x", "X", "a", []State{{ID: "a", Label: "line\nbreak"}}, nil)
	uassert.ErrorContains(t, err, "control character", "newline in label")

	_, err = NewWorkflow("x", "   ", "a", []State{{ID: "a", Label: "A"}}, nil)
	uassert.ErrorContains(t, err, "workflow name must be", "blank name")
}

func TestValidateTooManyStates(t *testing.T) {
	var states []State
	for i := 0; i <= MaxStates; i++ {
		id := "s" + string(rune('a'+i))
		states = append(states, State{ID: id, Label: id})
	}
	_, err := NewWorkflow("x", "X", "sa", states, nil)
	uassert.ErrorContains(t, err, "need 1 to 16 states")
}

// --- instances ---

func TestStartInInitialState(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	uassert.Equal(t, "proposed", in.State)
	uassert.Equal(t, uint(0), in.Version)
	uassert.False(t, in.NeedsReview)
	urequire.Equal(t, 1, len(in.Log))
	uassert.Equal(t, KindStart, in.Log[0].Kind)
	uassert.Equal(t, int64(10), in.Log[0].Height)
}

func TestStartRejectsRepeatedParticipants(t *testing.T) {
	w := handshake(t)
	_, err := Start(w, "i1", alice, []address{bob, bob}, 1)
	uassert.ErrorIs(t, err, ErrInvalidInstance)

	_, err = Start(w, "i1", alice, []address{alice}, 1)
	uassert.ErrorContains(t, err, "participant listed twice", "owner listed as participant")
}

func TestStartRejectsBadAddress(t *testing.T) {
	w := handshake(t)
	_, err := Start(w, "i1", alice, []address{address("g1notanaddress")}, 1)
	uassert.ErrorContains(t, err, "bad participant address")
}

// --- transitions ---

func TestApplyMovesStateAndBumpsVersion(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)

	out, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)
	uassert.Equal(t, "accepted", out.State)
	uassert.Equal(t, uint(1), out.Version)

	last := out.Log[len(out.Log)-1]
	uassert.Equal(t, KindTransition, last.Kind)
	uassert.Equal(t, "proposed", last.From)
	uassert.Equal(t, "accepted", last.To)
	uassert.Equal(t, bob, last.Caller)
	uassert.Equal(t, uint(1), last.Version)

	out, err = Apply(w, out, "complete", alice, 1, 12)
	urequire.NoError(t, err)
	uassert.Equal(t, "done", out.State)
	uassert.True(t, w.IsTerminal(out))
}

func TestApplyLeavesInputUntouched(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	out, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)

	// The old value is a snapshot: same state, same one-line log.
	uassert.Equal(t, "proposed", in.State)
	uassert.Equal(t, 1, len(in.Log))
	uassert.Equal(t, 2, len(out.Log))
}

func TestApplyUnknownTransition(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	out, err := Apply(w, in, "teleport", alice, 0, 11)
	uassert.ErrorIs(t, err, ErrUnknownTransition)
	uassert.Equal(t, "proposed", out.State)
}

func TestApplyWrongState(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	// "complete" leaves accepted, but the instance is still proposed.
	_, err := Apply(w, in, "complete", alice, 0, 11)
	uassert.ErrorIs(t, err, ErrWrongState)
}

// T7 (d): a caller without the role is rejected and nothing changes.
func TestRoleRejected(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)

	out, err := Apply(w, in, "accept", carol, 0, 11)
	uassert.ErrorIs(t, err, ErrRoleRejected)
	uassert.Equal(t, "proposed", out.State)
	uassert.False(t, out.NeedsReview)

	accepted, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)
	_, err = Apply(w, accepted, "complete", bob, 1, 12)
	uassert.ErrorIs(t, err, ErrRoleRejected, "participant cannot use an owner transition")
}

func TestRoleParticipantIncludesOwner(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	out, err := Apply(w, in, "accept", alice, 0, 11)
	urequire.NoError(t, err)
	uassert.Equal(t, "accepted", out.State)
}

func TestRoleAnyAdmitsStranger(t *testing.T) {
	w, err := Parse("open", "Open door", "closed, open", "push: closed > open @any")
	urequire.NoError(t, err)
	in, err := Start(w, "i1", alice, nil, 1)
	urequire.NoError(t, err)

	out, err := Apply(w, in, "push", carol, 0, 2)
	urequire.NoError(t, err)
	uassert.Equal(t, "open", out.State)
}

// T7 (a): two transitions sent with the same expected version. The first
// wins; the second is a version conflict and flags the instance.
func TestConflictSameVersion(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)

	first, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)

	second, err := Apply(w, first, "reject", alice, 0, 11)
	uassert.ErrorIs(t, err, ErrVersionConflict)
	uassert.ErrorContains(t, err, "have v1, expected v0")
	uassert.Equal(t, "accepted", second.State, "state is unchanged")
	uassert.Equal(t, uint(1), second.Version, "version is unchanged")
	uassert.True(t, second.NeedsReview)

	last := second.Log[len(second.Log)-1]
	uassert.Equal(t, KindConflict, last.Kind)
	uassert.Equal(t, "reject", last.Transition)
	uassert.Equal(t, alice, last.Caller)
}

// T7 (b): a transition built on a version that is several steps old.
func TestConflictStaleVersion(t *testing.T) {
	w, err := Parse("loop", "Loop", "a, b, c, end*", "ab: a > b; bc: b > c; ca: c > a; stop: c > end")
	urequire.NoError(t, err)
	in, err := Start(w, "i1", alice, []address{bob}, 1)
	urequire.NoError(t, err)
	for i, name := range []string{"ab", "bc", "ca"} {
		in, err = Apply(w, in, name, bob, uint(i), 2)
		urequire.NoError(t, err)
	}
	uassert.Equal(t, uint(3), in.Version)

	// bob still holds version 1 and asks for "bc" again.
	out, err := Apply(w, in, "bc", bob, 1, 3)
	uassert.ErrorIs(t, err, ErrVersionConflict)
	uassert.ErrorContains(t, err, "have v3, expected v1")
	uassert.Equal(t, "a", out.State)
	uassert.True(t, out.NeedsReview)
}

func TestConflictFromFutureVersion(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	out, err := Apply(w, in, "accept", bob, 5, 11)
	uassert.ErrorIs(t, err, ErrVersionConflict)
	uassert.True(t, out.NeedsReview)
}

func TestConflictByStrangerDoesNotFlag(t *testing.T) {
	w, err := Parse("open", "Open door", "closed, open", "push: closed > open @any")
	urequire.NoError(t, err)
	in, err := Start(w, "i1", alice, nil, 1)
	urequire.NoError(t, err)

	// carol may push, but a stale push from a non-member must not lock the owner out.
	out, err := Apply(w, in, "push", carol, 4, 2)
	uassert.ErrorIs(t, err, ErrVersionConflict)
	uassert.False(t, out.NeedsReview)
	uassert.Equal(t, 1, len(out.Log))
}

func TestNeedsReviewBlocksTransitions(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	flagged, _ := Apply(w, in, "accept", bob, 9, 11)
	urequire.True(t, flagged.NeedsReview)

	// Even the right version and the owner cannot transition; only Resolve can.
	_, err := Apply(w, flagged, "accept", alice, 0, 12)
	uassert.ErrorIs(t, err, ErrNeedsReview)
}

// --- guards ---

// T7 (c): a guard that panics halfway leaves the instance as it was.
func TestGuardPanicLeavesState(t *testing.T) {
	w := handshake(t)
	w.Transitions[0].Guard = func(in GuardInput) error {
		panic("deadline oracle is down")
	}
	in := startHandshake(t, w)

	out, err := Apply(w, in, "accept", bob, 0, 11)
	uassert.ErrorIs(t, err, ErrGuardRejected)
	uassert.ErrorContains(t, err, "guard panicked")
	uassert.Equal(t, "proposed", out.State)
	uassert.Equal(t, uint(0), out.Version)
	uassert.False(t, out.NeedsReview)
	uassert.Equal(t, 1, len(out.Log))
}

func TestGuardErrorLeavesState(t *testing.T) {
	w := handshake(t)
	w.Transitions[0].Guard = func(in GuardInput) error {
		if in.Height < 100 {
			return errors.New("too early")
		}
		return nil
	}
	in := startHandshake(t, w)

	out, err := Apply(w, in, "accept", bob, 0, 50)
	uassert.ErrorContains(t, err, "guard rejected the transition: too early")
	uassert.Equal(t, "proposed", out.State)

	out, err = Apply(w, in, "accept", bob, 0, 150)
	urequire.NoError(t, err)
	uassert.Equal(t, "accepted", out.State)
}

func TestGuardSeesTransitionDetails(t *testing.T) {
	w := handshake(t)
	var seen GuardInput
	w.Transitions[1].Guard = func(in GuardInput) error {
		seen = in
		return nil
	}
	in := startHandshake(t, w)
	_, err := Apply(w, in, "reject", bob, 0, 77)
	urequire.NoError(t, err)

	uassert.Equal(t, "hs", seen.Workflow)
	uassert.Equal(t, "i1", seen.Instance)
	uassert.Equal(t, "reject", seen.Transition)
	uassert.Equal(t, "proposed", seen.From)
	uassert.Equal(t, "rejected", seen.To)
	uassert.Equal(t, bob, seen.Caller)
	uassert.Equal(t, int64(77), seen.Height)
}

// --- review ---

// T7 (e): a conflict flags the instance; a non-owner cannot resolve it; the
// owner resolves it by picking a branch.
func TestConflictNeedsReviewOwnerResolves(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	flagged, err := Apply(w, in, "reject", bob, 3, 11)
	uassert.ErrorIs(t, err, ErrVersionConflict)
	urequire.True(t, flagged.NeedsReview)

	_, err = Resolve(w, flagged, "accept", bob, 0, 12)
	uassert.ErrorIs(t, err, ErrNotOwner, "participant cannot resolve")
	_, err = Resolve(w, flagged, "accept", carol, 0, 12)
	uassert.ErrorIs(t, err, ErrNotOwner, "stranger cannot resolve")

	out, err := Resolve(w, flagged, "accept", alice, 0, 12)
	urequire.NoError(t, err)
	uassert.Equal(t, "accepted", out.State)
	uassert.Equal(t, uint(1), out.Version)
	uassert.False(t, out.NeedsReview)
	last := out.Log[len(out.Log)-1]
	uassert.Equal(t, KindResolve, last.Kind)
	uassert.Equal(t, "accept", last.Transition)

	// Back to normal: the next step works with the new version.
	out, err = Apply(w, out, "complete", alice, 1, 13)
	urequire.NoError(t, err)
	uassert.Equal(t, "done", out.State)
}

func TestResolveStayKeepsState(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	flagged, _ := Apply(w, in, "accept", bob, 2, 11)

	out, err := Resolve(w, flagged, "", alice, 0, 12)
	urequire.NoError(t, err)
	uassert.Equal(t, "proposed", out.State)
	uassert.Equal(t, uint(1), out.Version, "resolving still bumps the version")
	uassert.False(t, out.NeedsReview)
}

func TestResolveRefusesBadCalls(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)

	_, err := Resolve(w, in, "", alice, 0, 11)
	uassert.ErrorIs(t, err, ErrNotInReview)

	flagged, _ := Apply(w, in, "accept", bob, 2, 11)
	_, err = Resolve(w, flagged, "", alice, 7, 12)
	uassert.ErrorIs(t, err, ErrVersionConflict, "the resolver is compare-and-set too")
	_, err = Resolve(w, flagged, "complete", alice, 0, 12)
	uassert.ErrorIs(t, err, ErrWrongState, "branch must leave the current state")
	_, err = Resolve(w, flagged, "fly", alice, 0, 12)
	uassert.ErrorIs(t, err, ErrUnknownTransition)
}

func TestResolveRunsGuard(t *testing.T) {
	w := handshake(t)
	w.Transitions[0].Guard = func(in GuardInput) error { panic("no") }
	in := startHandshake(t, w)
	flagged, _ := Apply(w, in, "reject", bob, 2, 11)

	out, err := Resolve(w, flagged, "accept", alice, 0, 12)
	uassert.ErrorIs(t, err, ErrGuardRejected)
	uassert.True(t, out.NeedsReview, "still flagged after a refused resolve")
}

func TestLogIsCapped(t *testing.T) {
	w, err := Parse("ping", "Ping pong", "ping, pong", "hit: ping > pong; back: pong > ping")
	urequire.NoError(t, err)
	in, err := Start(w, "i1", alice, nil, 1)
	urequire.NoError(t, err)
	names := []string{"hit", "back"}
	for i := 0; i < MaxLogEvents-1; i++ {
		in, err = Apply(w, in, names[i%2], alice, uint(i), 2)
		urequire.NoError(t, err)
	}
	_, err = Apply(w, in, names[(MaxLogEvents-1)%2], alice, in.Version, 3)
	uassert.ErrorIs(t, err, ErrLogFull)
}

// --- parsing ---

func TestParseHandshake(t *testing.T) {
	w, err := Parse("hs", "Handshake",
		"proposed=Proposed, accepted, done*=Done, rejected*",
		"accept: proposed > accepted; reject: proposed > rejected; complete: accepted > done @owner")
	urequire.NoError(t, err)

	uassert.Equal(t, "proposed", w.Initial)
	s, _ := w.StateByID("done")
	uassert.True(t, s.Terminal)
	uassert.Equal(t, "Done", s.Label)
	s, _ = w.StateByID("accepted")
	uassert.Equal(t, "accepted", s.Label, "label defaults to the id")

	tr, _ := w.TransitionByName("accept")
	uassert.Equal(t, RoleParticipant, tr.Role, "role defaults to participant")
	tr, _ = w.TransitionByName("complete")
	uassert.Equal(t, RoleOwner, tr.Role)
}

func TestParseRejectsMalformedSpecs(t *testing.T) {
	_, err := Parse("x", "X", "a, b", "go a > b")
	uassert.ErrorContains(t, err, `want "name: from > to"`)

	_, err = Parse("x", "X", "a, b", "go: a to b")
	uassert.ErrorContains(t, err, `want "from > to"`)

	_, err = Parse("x", "X", "", "")
	uassert.ErrorIs(t, err, ErrInvalidWorkflow, "no states at all")

	_, err = Parse("x", "X", strings.Repeat("a", MaxSpecLen+1), "")
	uassert.ErrorContains(t, err, "spec longer than")
}

// --- rendering ---

func TestRenderWorkflowEscapesNames(t *testing.T) {
	w, err := Parse("x", "Deal | [click](http://evil)", "a=*bold*, b", "go: a > b @any")
	urequire.NoError(t, err)
	out := RenderWorkflow(w)

	uassert.False(t, strings.Contains(out, "[click](http://evil)"), "link must be escaped")
	uassert.False(t, strings.Contains(out, "| *bold* |"), "emphasis must be escaped")
	uassert.True(t, strings.Contains(out, "| go | a | b | any | no |"))
}

func TestRenderInstanceShowsNextLinks(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	out := RenderInstance(w, in, "gno.land/r/demo/clockwork")

	uassert.True(t, strings.Contains(out, "State: **Proposed**"))
	uassert.True(t, strings.Contains(out,
		"/r/demo/clockwork$help&func=Transition&expectedVersion=0&instanceID=i1&name=accept"), out)
	uassert.True(t, strings.Contains(out, "| 0 | start in proposed |"))
}

func TestRenderInstanceNeedsReviewShowsResolveLinks(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	flagged, _ := Apply(w, in, "accept", bob, 4, 11)
	out := RenderInstance(w, flagged, "gno.land/r/demo/clockwork")

	uassert.True(t, strings.Contains(out, "**Needs review.**"))
	uassert.True(t, strings.Contains(out, "func=Resolve&branch=reject&expectedVersion=0&instanceID=i1"), out)
	uassert.False(t, strings.Contains(out, "func=Transition"), "no plain transitions while flagged")
}

func TestRenderInstanceFinished(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	in, _ = Apply(w, in, "reject", bob, 0, 11)
	out := RenderInstance(w, in, "gno.land/r/demo/clockwork")
	uassert.True(t, strings.Contains(out, "This instance is finished."))
	uassert.False(t, strings.Contains(out, "$help"))
}

func TestRenderInstanceLogIsNarrow(t *testing.T) {
	w := handshake(t)
	in := startHandshake(t, w)
	in, err := Apply(w, in, "accept", bob, 0, 11)
	urequire.NoError(t, err)
	in, _ = Apply(w, in, "complete", alice, 0, 12) // stale: flags the instance
	out := RenderInstance(w, in, "gno.land/r/demo/clockwork")
	// Short headers only: long ones wrapped one letter per line at 1280px.
	uassert.True(t, strings.Contains(out, "| ver | move | by | block |"), out)
	uassert.True(t, strings.Contains(out, "| 0 | start in proposed |"), out)
	uassert.True(t, strings.Contains(out, "| 1 | **accept**: proposed → accepted | g1vfhk…"), out)
	uassert.True(t, strings.Contains(out, "conflict on **complete** (stale version), flagged in accepted"), out)
	logPart := out[strings.Index(out, "### Log"):]
	uassert.False(t, strings.Contains(logPart, bob.String()), "callers are shortened in the log")
}
