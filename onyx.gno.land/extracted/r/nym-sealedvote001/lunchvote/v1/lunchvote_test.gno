package lunchvote

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-sealedvote001/sealedballot"
)

var (
	initObservedInitialized bool
	initObservedDomain      string
)

// init runs after lunchvote.gno's init(cur realm) in lexical file order,
// capturing the initial state produced under gno test's empty OriginCaller.
func init() {
	initObservedInitialized = Initialized()
	initObservedDomain = Domain()
}

func resetUninitializedForTest() {
	initialized = false
	engine = sealedballot.NewEngine("gno.land/r/nym-sealedvote001/lunchvote/v1")
}

func resetLunchVoteForTest() {
	initialized = true
	engine = sealedballot.NewEngine("gno.land/r/nym-sealedvote001/lunchvote/v1")
}

func assertPanicsContains(t *testing.T, wantSubstr string, fn func()) {
	t.Helper()
	var panicVal any
	var didPanic bool

	abortVal := revive(func() {
		defer func() {
			if r := recover(); r != nil {
				didPanic = true
				panicVal = r
			}
		}()
		fn()
	})

	val := abortVal
	if val == nil && didPanic {
		val = panicVal
	}
	if val == nil {
		t.Fatalf("expected panic containing %q, got none", wantSubstr)
	}
	got := ufmt.Sprintf("%v", val)
	if !strings.Contains(got, wantSubstr) {
		t.Fatalf("panic = %q, want substring %q", got, wantSubstr)
	}
}

func mustCommitment(t *testing.T, domain, pollID string, voter address, choice int, salt string) string {
	t.Helper()
	h, err := sealedballot.ComputeCommitment(domain, pollID, voter, choice, salt)
	if err != nil {
		t.Fatalf("ComputeCommitment failed: %v", err)
	}
	return h
}

func TestUninitializedFailClosed(cur realm, t *testing.T) {
	if initObservedDomain != "gno.land/r/nym-sealedvote001/lunchvote/v1" {
		t.Fatalf("initObservedDomain = %q, want gno.land/r/nym-sealedvote001/lunchvote/v1", initObservedDomain)
	}
	if initObservedInitialized {
		t.Fatalf("initObservedInitialized = true, want false under gno test")
	}

	resetUninitializedForTest()
	testing.SetHeight(100)

	alice := testutils.TestAddress("alice")
	testing.SetRealm(testing.NewUserRealm(alice))

	h := runtime.ChainHeight()
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CreatePoll(cross(cur), "Lunch", "Pick one", []string{"Tacos", "Sushi"}, h, h+5, h+10, 1)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CreatePollDelimited(cross(cur), "Lunch", "Pick one", "Tacos|Sushi", "|", h, h+5, h+10, 1)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CommitVote(cross(cur), "0000001", strings.Repeat("a", 64))
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		RevealVote(cross(cur), "0000001", 0, "alice-salt-01")
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		FinalizePoll(cross(cur), "0000001")
	})

	home := Render("")
	if !strings.Contains(home, "`(uninitialized)`") {
		t.Fatalf("expected Render(\"\") to show `(uninitialized)`, got:\n%s", home)
	}
}

func TestDirectUserAuthenticationEnforced(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetLunchVoteForTest()
	testing.SetHeight(200)

	// Create a valid poll via direct user call first.
	testing.SetRealm(testing.NewUserRealm(alice))
	pollID := CreatePoll(cross(cur), "Lunch Spot", "Open vote", []string{"Sushi", "Tacos"}, 200, 210, 220, 1)
	commitHash := mustCommitment(t, Domain(), pollID, alice, 0, "alice-salt-01")

	// Invalid non-empty user address must fail caller validation.
	testing.SetRealm(testing.NewUserRealm(address("bad")))
	assertPanicsContains(t, ErrInvalidAddress.Error(), func() {
		CreatePoll(cross(cur), "Bad", "Bad", []string{"A", "B"}, 200, 210, 220, 1)
	})
	assertPanicsContains(t, ErrInvalidAddress.Error(), func() {
		CreatePollDelimited(cross(cur), "Bad", "Bad", "A|B", "|", 200, 210, 220, 1)
	})

	// Intermediary code realm (even with OriginCaller == alice) must be rejected
	// on every mutating entrypoint via cur.Previous().IsUserCall().
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CreatePoll(cross(cur), "Spoof", "Desc", []string{"A", "B"}, 200, 210, 220, 1)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CreatePollDelimited(cross(cur), "Spoof", "Desc", "A|B", "|", 200, 210, 220, 1)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CommitVote(cross(cur), pollID, commitHash)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		RevealVote(cross(cur), pollID, 0, "alice-salt-01")
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		FinalizePoll(cross(cur), pollID)
	})

	// Verify intermediary realm is also blocked during Reveal and Ended phases.
	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), pollID, commitHash)

	testing.SetHeight(210)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		RevealVote(cross(cur), pollID, 0, "alice-salt-01")
	})

	testing.SetHeight(220)
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		FinalizePoll(cross(cur), pollID)
	})
}

func TestPermissionlessPollCreationAndHeightLimits(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	resetLunchVoteForTest()
	const now int64 = 1_000
	testing.SetHeight(now)

	// Multiple unrelated users can create polls permissionlessly.
	testing.SetRealm(testing.NewUserRealm(alice))
	id1 := CreatePoll(cross(cur), "Poll by Alice", "", []string{"A", "B"}, now, now+10, now+20, 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	id2 := CreatePoll(cross(cur), "Poll by Bob", "", []string{"X", "Y"}, now+10, now+20, now+30, 1)
	if id1 != "0000001" || id2 != "0000002" || PollCount() != 2 {
		t.Fatalf("unexpected permissionless poll creation: id1=%q id2=%q count=%d", id1, id2, PollCount())
	}

	// Chronological ordering errors fail with ErrInvalidPollConfig.
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePoll(cross(cur), "Past", "", []string{"A", "B"}, now-1, now+10, now+20, 1)
	})
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePoll(cross(cur), "ZeroCommit", "", []string{"A", "B"}, now, now, now+10, 1)
	})
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePoll(cross(cur), "ZeroReveal", "", []string{"A", "B"}, now, now+10, now+10, 1)
	})

	// Start delay boundary: MaxStartDelay (10,000) succeeds; 10,001 fails.
	_ = CreatePoll(cross(cur), "MaxStart", "", []string{"A", "B"}, now+MaxStartDelay, now+MaxStartDelay+1, now+MaxStartDelay+2, 1)
	assertPanicsContains(t, ErrStartDelayTooLong.Error(), func() {
		CreatePoll(cross(cur), "OverStart", "", []string{"A", "B"}, now+MaxStartDelay+1, now+MaxStartDelay+2, now+MaxStartDelay+3, 1)
	})

	// Commit duration boundary: MaxCommitDuration (50,000) succeeds; 50,001 fails.
	_ = CreatePoll(cross(cur), "MaxCommit", "", []string{"A", "B"}, now, now+MaxCommitDuration, now+MaxCommitDuration+1, 1)
	assertPanicsContains(t, ErrCommitDurationTooLong.Error(), func() {
		CreatePoll(cross(cur), "OverCommit", "", []string{"A", "B"}, now, now+MaxCommitDuration+1, now+MaxCommitDuration+2, 1)
	})

	// Reveal duration boundary: MaxRevealDuration (50,000) succeeds; 50,001 fails.
	_ = CreatePoll(cross(cur), "MaxReveal", "", []string{"A", "B"}, now, now+1, now+1+MaxRevealDuration, 1)
	assertPanicsContains(t, ErrRevealDurationTooLong.Error(), func() {
		CreatePoll(cross(cur), "OverReveal", "", []string{"A", "B"}, now, now+1, now+1+MaxRevealDuration+1, 1)
	})

	// Interpretation A combined duration: revealEndHeight - startHeight == 100,000
	// combined with MaxStartDelay == 10,000 reaches horizon 110,000 blocks from now.
	maxCombinedID := CreatePoll(
		cross(cur),
		"MaxHorizon",
		"",
		[]string{"A", "B"},
		now+MaxStartDelay,
		now+MaxStartDelay+MaxCommitDuration,
		now+MaxStartDelay+MaxCombinedDuration,
		1,
	)
	s, ok := GetPoll(maxCombinedID)
	if !ok || s.RevealEndHeight-now != 110_000 {
		t.Fatalf("unexpected max horizon poll summary: ok=%v summary=%+v", ok, s)
	}
}

func TestLifetimePollCap(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	resetLunchVoteForTest()
	const now int64 = 400
	testing.SetHeight(now)
	testing.SetRealm(testing.NewUserRealm(alice))

	// Create MaxPolls-1 polls; creation succeeds while PollCount() < MaxPolls.
	var lastID string
	for i := 0; i < MaxPolls-1; i++ {
		lastID = CreatePoll(cross(cur), "P", "", []string{"Yes", "No"}, now, now+10, now+20, 1)
	}
	if PollCount() != MaxPolls-1 || lastID == "" {
		t.Fatalf("unexpected state below cap: PollCount=%d lastID=%q", PollCount(), lastID)
	}

	// Creating the MaxPolls-th poll (PollCount() == 999 < 1000) succeeds.
	testing.SetRealm(testing.NewUserRealm(bob))
	finalID := CreatePoll(cross(cur), "Final Allowed Poll", "", []string{"Yes", "No"}, now, now+10, now+20, 1)
	if PollCount() != MaxPolls || finalID == "" || finalID == lastID {
		t.Fatalf("unexpected state at cap: PollCount=%d finalID=%q", PollCount(), finalID)
	}

	// Once PollCount() == MaxPolls, CreatePoll and CreatePollDelimited panic with ErrMaxPollsReached
	// and leave PollCount() unchanged.
	assertPanicsContains(t, ErrMaxPollsReached.Error(), func() {
		CreatePoll(cross(cur), "Overflow Poll", "", []string{"Yes", "No"}, now, now+10, now+20, 1)
	})
	assertPanicsContains(t, ErrMaxPollsReached.Error(), func() {
		CreatePollDelimited(cross(cur), "Overflow Delim Poll", "", "Yes|No", "|", now, now+10, now+20, 1)
	})
	if PollCount() != MaxPolls {
		t.Fatalf("PollCount() mutated on rejected CreatePoll: got %d, want %d", PollCount(), MaxPolls)
	}

	// Direct user caller authentication still runs before the cap check.
	testing.SetOriginCaller(bob)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CreatePoll(cross(cur), "Proxy", "", []string{"Yes", "No"}, now, now+10, now+20, 1)
	})

	// Existing polls remain fully operational and bounded-rendered after reaching MaxPolls.
	hBob := mustCommitment(t, Domain(), finalID, bob, 0, "bob-salt-cap")
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), finalID, hBob)

	testing.SetHeight(now + 10)
	RevealVote(cross(cur), finalID, 0, "bob-salt-cap")

	testing.SetHeight(now + 20)
	sum := FinalizePoll(cross(cur), finalID)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[0] != 1 {
		t.Fatalf("unexpected finalized summary at poll cap: %+v", sum)
	}

	home := Render("")
	if !strings.Contains(home, "Showing latest 20 of 1000 polls.") {
		t.Fatalf("home render missing bounded summary at cap:\n%s", home)
	}
}

func TestMaxCommitmentsPerPoll(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")

	resetLunchVoteForTest()
	const now int64 = 600
	testing.SetHeight(now)

	testing.SetRealm(testing.NewUserRealm(alice))
	pollID := CreatePoll(cross(cur), "Capacity Poll", "", []string{"Yes", "No"}, now, now+10, now+20, 2)

	// First commitment below limit succeeds and duplicate commit fails.
	hAlice := mustCommitment(t, Domain(), pollID, alice, 0, "alice-salt-cap1")
	CommitVote(cross(cur), pollID, hAlice)
	assertPanicsContains(t, sealedballot.ErrAlreadyCommitted.Error(), func() {
		CommitVote(cross(cur), pollID, hAlice)
	})

	// Add MaxCommitmentsPerPoll - 2 unique filler commitments (total: MaxCommitmentsPerPoll - 1).
	fillerHash := strings.Repeat("a", 64)
	for i := 0; i < MaxCommitmentsPerPoll-2; i++ {
		voter := testutils.TestAddress("filler-" + strconv.Itoa(i))
		testing.SetRealm(testing.NewUserRealm(voter))
		CommitVote(cross(cur), pollID, fillerHash)
	}

	sum, ok := GetPoll(pollID)
	if !ok || sum.CommitCount != MaxCommitmentsPerPoll-1 {
		t.Fatalf("unexpected commit count below cap: ok=%v count=%d", ok, sum.CommitCount)
	}

	// Final allowed commitment (MaxCommitmentsPerPoll-th) succeeds.
	hBob := mustCommitment(t, Domain(), pollID, bob, 0, "bob-salt-cap500")
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), pollID, hBob)
	if sum, ok := GetPoll(pollID); !ok || sum.CommitCount != MaxCommitmentsPerPoll {
		t.Fatalf("expected CommitCount=%d, got ok=%v count=%d", MaxCommitmentsPerPoll, ok, sum.CommitCount)
	}

	// Next new voter commitment is rejected with ErrMaxCommitmentsReached.
	hCarol := mustCommitment(t, Domain(), pollID, carol, 1, "carol-salt-over")
	testing.SetRealm(testing.NewUserRealm(carol))
	assertPanicsContains(t, ErrMaxCommitmentsReached.Error(), func() {
		CommitVote(cross(cur), pollID, hCarol)
	})
	if HasCommitted(pollID, carol) {
		t.Fatalf("rejected voter should not be recorded as committed")
	}
	if sum, _ := GetPoll(pollID); sum.CommitCount != MaxCommitmentsPerPoll {
		t.Fatalf("CommitCount mutated after rejection: got %d, want %d", sum.CommitCount, MaxCommitmentsPerPoll)
	}

	// Caller authentication and duplicate-commit protections remain intact at capacity.
	testing.SetOriginCaller(carol)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CommitVote(cross(cur), pollID, hCarol)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, sealedballot.ErrAlreadyCommitted.Error(), func() {
		CommitVote(cross(cur), pollID, hAlice)
	})

	// Existing committed voters can still reveal and finalize after commitment cap is reached.
	testing.SetHeight(now + 10)
	RevealVote(cross(cur), pollID, 0, "alice-salt-cap1")
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), pollID, 0, "bob-salt-cap500")

	testing.SetHeight(now + 20)
	testing.SetRealm(testing.NewUserRealm(dave))
	finalSum := FinalizePoll(cross(cur), pollID)
	if !finalSum.Finalized || !finalSum.QuorumMet || finalSum.RevealCount != 2 || finalSum.Counts[0] != 2 {
		t.Fatalf("unexpected finalized summary at commitment cap: %+v", finalSum)
	}
}

func TestLifecycleDomainIsolationTiesAndZeroReveal(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	resetLunchVoteForTest()
	testing.SetHeight(300)
	testing.SetRealm(testing.NewUserRealm(alice))

	// Poll 1: Starts in the future [310, 320, 330), quorum=2, ends in a 1-1 tie.
	p1 := CreatePoll(cross(cur), "Tie Vote", "A vs B", []string{"Alpha", "Beta"}, 310, 320, 330, 2)
	// Poll 2: Starts immediately [300, 305, 310), quorum=0, receives zero reveals.
	p2 := CreatePoll(cross(cur), "Empty Poll", "Nobody reveals", []string{"One", "Two"}, 300, 305, 310, 0)

	// Cannot commit while PENDING.
	hAlice := mustCommitment(t, Domain(), p1, alice, 0, "alice-salt-01")
	assertPanicsContains(t, sealedballot.ErrWrongPhase.Error(), func() {
		CommitVote(cross(cur), p1, hAlice)
	})

	// Zero-reveal poll allows finalization at RevealEndHeight, but QuorumMet stays false.
	testing.SetHeight(310)
	testing.SetRealm(testing.NewUserRealm(carol))
	emptySum := FinalizePoll(cross(cur), p2)
	if !emptySum.Finalized || emptySum.QuorumMet || len(emptySum.WinningIndices) != 0 {
		t.Fatalf("expected QuorumMet=false and no winners on zero-reveal poll: %+v", emptySum)
	}

	// At height 310, p1 enters COMMIT phase.
	ph, err := PollPhase(p1)
	if err != nil || ph != sealedballot.PhaseCommit {
		t.Fatalf("PollPhase(p1) = (%v, %v), want PhaseCommit", ph, err)
	}

	// Cross-realm commitment (bound to council/v1 domain instead of lunchvote/v1) fails on reveal.
	wrongDomainHash := mustCommitment(t, "gno.land/r/nym-sealedvote001/council/v1", p1, carol, 0, "carol-salt-01")
	hBob := mustCommitment(t, Domain(), p1, bob, 1, "bob-salt-0001")

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), p1, hAlice)
	assertPanicsContains(t, sealedballot.ErrAlreadyCommitted.Error(), func() {
		CommitVote(cross(cur), p1, hAlice)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), p1, hBob)
	testing.SetRealm(testing.NewUserRealm(carol))
	CommitVote(cross(cur), p1, wrongDomainHash)

	if !HasCommitted(p1, alice) || !HasCommitted(p1, bob) || !HasCommitted(p1, carol) {
		t.Fatalf("expected HasCommitted true for alice, bob, and carol")
	}

	// Advance to REVEAL phase [320, 330).
	testing.SetHeight(320)
	assertPanicsContains(t, sealedballot.ErrCommitmentMismatch.Error(), func() {
		RevealVote(cross(cur), p1, 0, "carol-salt-01")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	RevealVote(cross(cur), p1, 0, "alice-salt-01")
	assertPanicsContains(t, sealedballot.ErrAlreadyRevealed.Error(), func() {
		RevealVote(cross(cur), p1, 0, "alice-salt-01")
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), p1, 1, "bob-salt-0001")
	if !HasRevealed(p1, alice) || !HasRevealed(p1, bob) || HasRevealed(p1, carol) {
		t.Fatalf("unexpected HasRevealed states")
	}

	// Premature finalization fails.
	assertPanicsContains(t, sealedballot.ErrWrongPhase.Error(), func() {
		FinalizePoll(cross(cur), p1)
	})

	// Anyone may finalize after RevealEndHeight (330); tie preserves ascending indices [0, 1].
	testing.SetHeight(330)
	testing.SetRealm(testing.NewUserRealm(carol))
	tieSum := FinalizePoll(cross(cur), p1)
	if !tieSum.Finalized || !tieSum.QuorumMet || len(tieSum.WinningIndices) != 2 || tieSum.WinningIndices[0] != 0 || tieSum.WinningIndices[1] != 1 {
		t.Fatalf("unexpected tie summary: %+v", tieSum)
	}
}

func TestRenderSanitizationAndPaginationBounds(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	resetLunchVoteForTest()
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(alice))

	for i := 0; i < 24; i++ {
		CreatePoll(cross(cur), "Lunch "+strconv.Itoa(i), "Desc", []string{"Yes", "No"}, 500, 510, 520, 1)
	}

	evilTitle := "[click](javascript:alert(1)) `break`"
	evilDesc := "# Fake Heading\n[xss](javascript:alert(2)) <gno-button/>"
	evilOpt := "[opt](https://evil.test) `x`"
	evilID := CreatePoll(cross(cur), evilTitle, evilDesc, []string{evilOpt, "Safe"}, 500, 510, 520, 1)

	home := Render("")
	if !strings.Contains(home, "Showing latest 20 of 25 polls.") {
		t.Fatalf("home render missing poll pagination notice:\n%s", home)
	}
	if strings.Contains(home, "[click](javascript:") {
		t.Fatalf("unescaped link in home Render:\n%s", home)
	}
	if want := sanitize.InlineText(evilTitle); !strings.Contains(home, want) {
		t.Fatalf("expected sanitized title %q in home Render", want)
	}

	detail := Render(evilID)
	if strings.Contains(detail, "[xss](javascript:") || strings.Contains(detail, "[opt](https://evil.test)") || (strings.Contains(detail, "<gno-button") && !strings.Contains(detail, "\\<gno-button")) {
		t.Fatalf("unescaped markdown injection in detail Render:\n%s", detail)
	}
	if wantDesc := sanitize.InlineText(evilDesc); !strings.Contains(detail, wantDesc) {
		t.Fatalf("expected sanitized description %q in detail Render", wantDesc)
	}
	if wantOpt := sanitize.InlineText(evilOpt); !strings.Contains(detail, wantOpt) {
		t.Fatalf("expected sanitized option %q in detail Render", wantOpt)
	}

	badPath := "x`y`z"
	notFound := Render(badPath)
	if wantPath := sanitize.InlineCode(badPath); !strings.Contains(notFound, wantPath) {
		t.Fatalf("expected safe InlineCode path %q in Render(unknown)", wantPath)
	}

	if got := ListPolls(-1, 1); got != nil {
		t.Fatalf("ListPolls(-1, 1) = %v, want nil", got)
	}
	if got := ListPolls(0, 0); got != nil {
		t.Fatalf("ListPolls(0, 0) = %v, want nil", got)
	}
	if got := ListPolls(0, MaxPageSize+100); len(got) != 25 {
		t.Fatalf("ListPolls(0, MaxPageSize+100) len = %d, want 25", len(got))
	}
	if got := ListPolls(20, 10); len(got) != 5 {
		t.Fatalf("ListPolls(20, 10) len = %d, want 5", len(got))
	}
}

func TestEndToEndLunchVoteFlowAndRender(cur realm, t *testing.T) {
	alice := address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")
	dave := testutils.TestAddress("dave")

	resetLunchVoteForTest()
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(alice))
	pollID := CreatePoll(
		cross(cur),
		"Friday Team Lunch",
		"Menu v1.0 poll",
		[]string{"Sushi", "Tacos"},
		100,
		105,
		110,
		2,
	)
	if pollID != "0000001" {
		t.Fatalf("pollID = %q, want 0000001", pollID)
	}

	hBob := mustCommitment(t, Domain(), pollID, bob, 1, "bob-salt-0099")
	hCarol := mustCommitment(t, Domain(), pollID, carol, 1, "carol-salt-99")

	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), pollID, hBob)
	testing.SetRealm(testing.NewUserRealm(carol))
	CommitVote(cross(cur), pollID, hCarol)

	testing.SetHeight(105)
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), pollID, 1, "bob-salt-0099")
	testing.SetRealm(testing.NewUserRealm(carol))
	RevealVote(cross(cur), pollID, 1, "carol-salt-99")

	testing.SetHeight(110)
	testing.SetRealm(testing.NewUserRealm(dave))
	sum := FinalizePoll(cross(cur), pollID)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[1] != 2 || len(sum.WinningIndices) != 1 || sum.WinningIndices[0] != 1 {
		t.Fatalf("unexpected summary: %+v", sum)
	}

	wantRender := "# Friday Team Lunch\n\n" +
		"- Poll ID: `0000001`\n" +
		"- Phase: FINALIZED\n" +
		"- Creator: `g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm`\n" +
		"- Current Height: 110\n" +
		"- Commit Window: [100, 105)\n" +
		"- Reveal Window: [105, 110)\n" +
		"- Quorum: 2\n" +
		"- Commits: 2\n" +
		"- Reveals: 2\n\n" +
		"## Description\n\n" +
		"Menu v1\\.0 poll\n\n" +
		"## Options\n\n" +
		"0. Sushi — 0 votes\n" +
		"1. Tacos — 2 votes\n\n" +
		"## Finalized Result\n\n" +
		"- Tallied At Height: 110\n" +
		"- Quorum Met: true\n" +
		"- Winners: Tacos\n\n" +
		"[Back to LunchVote](/r/nym-sealedvote001/lunchvote/v1)\n"

	gotRender := Render(pollID)
	if gotRender != wantRender {
		t.Fatalf("Render(pollID) mismatch:\n--- got ---\n%s\n--- want ---\n%s", gotRender, wantRender)
	}
}

func TestCreatePollDelimitedValidationAndFlow(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	resetLunchVoteForTest()
	const now int64 = 700
	testing.SetHeight(now)

	// Non-user proxy call is rejected before option parsing.
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CreatePollDelimited(cross(cur), "Spoof", "Desc", "Sushi|Tacos", "|", now, now+10, now+20, 1)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CreatePollDelimited(cross(cur), "Spoof", "Desc", "Sushi|Tacos", "bad-delim", now, now+10, now+20, 1)
	})

	testing.SetRealm(testing.NewUserRealm(alice))

	// Invalid delimiters rejected.
	for _, badDelim := range []string{"", " ", "\t", "\r", "::", "||", "abc", "\x00"} {
		assertPanicsContains(t, ErrInvalidDelimiter.Error(), func() {
			CreatePollDelimited(cross(cur), "Bad Delim", "Desc", "Sushi|Tacos", badDelim, now, now+10, now+20, 1)
		})
	}

	// Empty options, empty segments, duplicates, too few, too many, and oversized input rejected.
	tooManyOpts := make([]string, sealedballot.MaxOptions+1)
	maxAllowedOpts := make([]string, sealedballot.MaxOptions)
	for i := 0; i < sealedballot.MaxOptions+1; i++ {
		tooManyOpts[i] = "Opt" + strconv.Itoa(i)
		if i < sealedballot.MaxOptions {
			maxAllowedOpts[i] = "Opt" + strconv.Itoa(i)
		}
	}
	tooManyStr := strings.Join(tooManyOpts, "|")
	maxAllowedStr := strings.Join(maxAllowedOpts, "|")
	oversizedStr := strings.Repeat("a", MaxDelimitedOptionsLen-1) + "|b"

	invalidCases := []struct {
		opts  string
		delim string
	}{
		{"", "|"},
		{"   ", "|"},
		{"OnlyOne", "|"},
		{"Sushi||Tacos", "|"},
		{"|Sushi|Tacos", "|"},
		{"Sushi|Tacos|", "|"},
		{"Sushi|   |Tacos", "|"},
		{"Sushi|Sushi", "|"},
		{" Sushi |Sushi", "|"},
		{strings.Repeat("x", sealedballot.MaxOptionLen+1) + "|Tacos", "|"},
		{tooManyStr, "|"},
		{oversizedStr, "|"},
	}
	for _, tc := range invalidCases {
		assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
			CreatePollDelimited(cross(cur), "Invalid", "Desc", tc.opts, tc.delim, now, now+10, now+20, 1)
		})
	}

	// Height bounds and existing poll validation rules still enforced.
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePollDelimited(cross(cur), "   ", "Desc", "Sushi|Tacos", "|", now, now+10, now+20, 1)
	})
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePollDelimited(cross(cur), "Past", "Desc", "Sushi|Tacos", "|", now-1, now+10, now+20, 1)
	})
	assertPanicsContains(t, ErrStartDelayTooLong.Error(), func() {
		CreatePollDelimited(cross(cur), "FarStart", "Desc", "Sushi|Tacos", "|", now+MaxStartDelay+1, now+MaxStartDelay+2, now+MaxStartDelay+3, 1)
	})
	assertPanicsContains(t, ErrCommitDurationTooLong.Error(), func() {
		CreatePollDelimited(cross(cur), "LongCommit", "Desc", "Sushi|Tacos", "|", now, now+MaxCommitDuration+1, now+MaxCommitDuration+2, 1)
	})
	assertPanicsContains(t, ErrRevealDurationTooLong.Error(), func() {
		CreatePollDelimited(cross(cur), "LongReveal", "Desc", "Sushi|Tacos", "|", now, now+1, now+1+MaxRevealDuration+1, 1)
	})

	// Valid delimited options across all supported delimiters (|, ;, ,, \n) and max 32 boundary.
	idPipe := CreatePollDelimited(cross(cur), "Pipe Lunch", "Use |", " Sushi | Tacos | Ramen ", "|", now, now+5, now+10, 2)
	idSemi := CreatePollDelimited(cross(cur), "Semi Lunch", "Use ;", "Pizza;Pasta", ";", now, now+5, now+10, 1)
	idComma := CreatePollDelimited(cross(cur), "Comma Lunch", "Use ,", "Salad,Soup", ",", now, now+5, now+10, 1)
	idNewline := CreatePollDelimited(cross(cur), "Line Lunch", "Use LF", "Burger\nFries", "\n", now, now+5, now+10, 1)
	idMax := CreatePollDelimited(cross(cur), "Max 32", "Boundary", maxAllowedStr, "|", now, now+5, now+10, 1)

	if sum, ok := GetPoll(idPipe); !ok || len(sum.Options) != 3 || sum.Options[0] != "Sushi" || sum.Options[1] != "Tacos" || sum.Options[2] != "Ramen" {
		t.Fatalf("unexpected pipe poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idSemi); !ok || len(sum.Options) != 2 || sum.Options[0] != "Pizza" || sum.Options[1] != "Pasta" {
		t.Fatalf("unexpected semicolon poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idComma); !ok || len(sum.Options) != 2 || sum.Options[0] != "Salad" || sum.Options[1] != "Soup" {
		t.Fatalf("unexpected comma poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idNewline); !ok || len(sum.Options) != 2 || sum.Options[0] != "Burger" || sum.Options[1] != "Fries" {
		t.Fatalf("unexpected newline poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idMax); !ok || len(sum.Options) != sealedballot.MaxOptions {
		t.Fatalf("unexpected max-options poll summary: ok=%v len=%d", ok, len(sum.Options))
	}

	// End-to-end sealed vote on delimited poll idPipe.
	hBob := mustCommitment(t, Domain(), idPipe, bob, 1, "bob-delim-01")
	hCarol := mustCommitment(t, Domain(), idPipe, carol, 1, "carol-delim-02")

	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), idPipe, hBob)
	testing.SetRealm(testing.NewUserRealm(carol))
	CommitVote(cross(cur), idPipe, hCarol)

	testing.SetHeight(now + 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), idPipe, 1, "bob-delim-01")
	testing.SetRealm(testing.NewUserRealm(carol))
	RevealVote(cross(cur), idPipe, 1, "carol-delim-02")

	testing.SetHeight(now + 10)
	testing.SetRealm(testing.NewUserRealm(alice))
	sum := FinalizePoll(cross(cur), idPipe)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[1] != 2 || len(sum.WinningIndices) != 1 || sum.WinningIndices[0] != 1 {
		t.Fatalf("unexpected finalized summary on delimited poll: %+v", sum)
	}
}
