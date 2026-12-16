package council

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/nym-sealedvote001/sealedballot"
)

var (
	initObservedOwner  address
	initObservedDomain string
)

// init runs after council.gno's init(cur realm) in lexical file order,
// capturing the initial state produced under gno test's empty OriginCaller.
func init() {
	initObservedOwner = Owner()
	initObservedDomain = Domain()
}

func resetUninitializedForTest() {
	owner = nil
	members = avl.Tree{}
	engine = sealedballot.NewEngine("gno.land/r/nym-sealedvote001/council/v1")
}

func resetCouncilForTest(ownerAddr address) {
	owner = ownable.NewWithAddress(ownerAddr)
	members = avl.Tree{}
	engine = sealedballot.NewEngine("gno.land/r/nym-sealedvote001/council/v1")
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
	if initObservedDomain != "gno.land/r/nym-sealedvote001/council/v1" {
		t.Fatalf("initObservedDomain = %q, want gno.land/r/nym-sealedvote001/council/v1", initObservedDomain)
	}
	if initObservedOwner != address("") {
		t.Fatalf("initObservedOwner = %q, want empty under gno test", initObservedOwner)
	}

	// Isolate state explicitly so this test is independent of execution order.
	resetUninitializedForTest()
	testing.SetHeight(100)

	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	testing.SetRealm(testing.NewUserRealm(alice))

	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		AddMember(cross(cur), bob)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		RemoveMember(cross(cur), bob)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		TransferOwnership(cross(cur), bob)
	})
	h := runtime.ChainHeight()
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CreatePoll(cross(cur), "Title", "Desc", []string{"A", "B"}, h, h+5, h+10, 1)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CreatePollDelimited(cross(cur), "Title", "Desc", "A|B", "|", h, h+5, h+10, 1)
	})
	assertPanicsContains(t, ErrNotMember.Error(), func() {
		CommitVote(cross(cur), "0000001", strings.Repeat("a", 64))
	})

	home := Render("")
	if !strings.Contains(home, "(uninitialized)") {
		t.Fatalf("expected Render(\"\") to show uninitialized owner, got:\n%s", home)
	}
}

func TestOwnerAllowlistAndTransfer(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	newAdmin := testutils.TestAddress("newadmin")

	resetCouncilForTest(admin)
	testing.SetHeight(150)
	testing.SetRealm(testing.NewUserRealm(admin))

	if Owner() != admin {
		t.Fatalf("Owner() = %s, want %s", Owner(), admin)
	}

	// Non-owner cannot add/remove members, create polls, or transfer ownership.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		AddMember(cross(cur), alice)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		RemoveMember(cross(cur), alice)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		TransferOwnership(cross(cur), alice)
	})
	h := runtime.ChainHeight()
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePoll(cross(cur), "P1", "D", []string{"A", "B"}, h, h+5, h+10, 1)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePollDelimited(cross(cur), "P1", "D", "A|B", "|", h, h+5, h+10, 1)
	})

	// Owner manages allowlist with validation.
	testing.SetRealm(testing.NewUserRealm(admin))
	assertPanicsContains(t, ErrInvalidAddress.Error(), func() {
		AddMember(cross(cur), address("bad"))
	})
	AddMember(cross(cur), alice)
	AddMember(cross(cur), bob)
	assertPanicsContains(t, ErrAlreadyMember.Error(), func() {
		AddMember(cross(cur), alice)
	})

	if !IsMember(alice) || !IsMember(bob) || IsMember(admin) || IsMember(address("bad")) {
		t.Fatalf("unexpected IsMember results")
	}
	if MemberCount() != 2 {
		t.Fatalf("MemberCount() = %d, want 2", MemberCount())
	}
	if got := ListMembers(-1, 1); got != nil {
		t.Fatalf("ListMembers(-1, 1) = %v, want nil", got)
	}
	if got := ListMembers(0, 0); got != nil {
		t.Fatalf("ListMembers(0, 0) = %v, want nil", got)
	}
	if page := ListMembers(1, 1); len(page) != 1 {
		t.Fatalf("ListMembers(1, 1) len = %d, want 1", len(page))
	}

	// RemoveMember validation.
	assertPanicsContains(t, ErrMemberNotFound.Error(), func() {
		RemoveMember(cross(cur), newAdmin)
	})
	RemoveMember(cross(cur), bob)
	if IsMember(bob) || MemberCount() != 1 {
		t.Fatalf("RemoveMember failed to update allowlist")
	}

	// Ownership transfer revokes old owner and enables new owner.
	TransferOwnership(cross(cur), newAdmin)
	if Owner() != newAdmin {
		t.Fatalf("Owner() = %s, want %s", Owner(), newAdmin)
	}
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		AddMember(cross(cur), bob)
	})
	testing.SetRealm(testing.NewUserRealm(newAdmin))
	AddMember(cross(cur), bob)
	if !IsMember(bob) {
		t.Fatalf("new owner failed to add member")
	}
}

func TestIntermediaryRealmCannotImpersonate(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	resetCouncilForTest(admin)
	testing.SetHeight(200)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddMember(cross(cur), alice)
	pollID := CreatePoll(cross(cur), "Council Vote", "Pick one", []string{"Yes", "No"}, 200, 210, 220, 1)

	// Intermediary code realm with OriginCaller == admin cannot spoof owner.
	testing.SetOriginCaller(admin)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		AddMember(cross(cur), bob)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		TransferOwnership(cross(cur), bob)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePoll(cross(cur), "Fake", "Desc", []string{"A", "B"}, 200, 210, 220, 1)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePollDelimited(cross(cur), "Fake", "Desc", "A|B", "|", 200, 210, 220, 1)
	})

	// Intermediary code realm with OriginCaller == allowlisted alice cannot spoof voter on CommitVote.
	commitHash := mustCommitment(t, Domain(), pollID, alice, 0, "alice-salt-01")
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, ErrNotMember.Error(), func() {
		CommitVote(cross(cur), pollID, commitHash)
	})

	// Direct EOA alice commits cleanly.
	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), pollID, commitHash)

	// Advance to Reveal phase; intermediary realm with OriginCaller == alice cannot reveal alice's vote.
	testing.SetHeight(210)
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/proxy"))
	assertPanicsContains(t, sealedballot.ErrNoCommitment.Error(), func() {
		RevealVote(cross(cur), pollID, 0, "alice-salt-01")
	})
}

func TestRemovedMemberRetainsRevealAndLifecycle(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	outsider := testutils.TestAddress("outsider")

	resetCouncilForTest(admin)
	testing.SetHeight(300)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddMember(cross(cur), alice)
	AddMember(cross(cur), bob)

	p1 := CreatePoll(cross(cur), "Budget", "Approve Q1", []string{"Approve", "Reject"}, 300, 310, 320, 2)
	p2 := CreatePoll(cross(cur), "Followup", "Next item", []string{"A", "B"}, 300, 310, 320, 1)

	// Owner not added to allowlist cannot commit.
	adminHash := mustCommitment(t, Domain(), p1, admin, 0, "admin-salt-01")
	assertPanicsContains(t, ErrNotMember.Error(), func() {
		CommitVote(cross(cur), p1, adminHash)
	})

	// Non-member outsider cannot commit.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanicsContains(t, ErrNotMember.Error(), func() {
		CommitVote(cross(cur), p1, mustCommitment(t, Domain(), p1, outsider, 0, "out-salt-001"))
	})

	// Alice and Bob commit on p1 during PhaseCommit.
	hAlice := mustCommitment(t, Domain(), p1, alice, 0, "alice-salt-01")
	hBob := mustCommitment(t, Domain(), p1, bob, 0, "bob-salt-0001")

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), p1, hAlice)
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), p1, hBob)

	if !HasCommitted(p1, alice) || !HasCommitted(p1, bob) {
		t.Fatalf("expected HasCommitted true for alice and bob")
	}

	// Owner removes Bob mid-poll.
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveMember(cross(cur), bob)

	// Removed Bob cannot commit on p2.
	testing.SetRealm(testing.NewUserRealm(bob))
	assertPanicsContains(t, ErrNotMember.Error(), func() {
		CommitVote(cross(cur), p2, mustCommitment(t, Domain(), p2, bob, 0, "bob-salt-0002"))
	})

	// Advance to Reveal phase (310).
	testing.SetHeight(310)
	ph, err := PollPhase(p1)
	if err != nil || ph != sealedballot.PhaseReveal {
		t.Fatalf("PollPhase = (%v, %v), want PhaseReveal", ph, err)
	}

	// Alice cannot reveal Bob's commitment; Bob (though removed) CAN reveal his own.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, sealedballot.ErrCommitmentMismatch.Error(), func() {
		RevealVote(cross(cur), p1, 0, "bob-salt-0001")
	})
	RevealVote(cross(cur), p1, 0, "alice-salt-01")

	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), p1, 0, "bob-salt-0001")

	if !HasRevealed(p1, alice) || !HasRevealed(p1, bob) {
		t.Fatalf("expected HasRevealed true for alice and bob")
	}

	// Finalize before RevealEndHeight fails.
	testing.SetRealm(testing.NewUserRealm(outsider))
	assertPanicsContains(t, sealedballot.ErrWrongPhase.Error(), func() {
		FinalizePoll(cross(cur), p1)
	})

	// After RevealEndHeight (320), non-owner outsider can finalize permissionlessly.
	testing.SetHeight(320)
	sum := FinalizePoll(cross(cur), p1)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[0] != 2 || len(sum.WinningIndices) != 1 || sum.WinningIndices[0] != 0 {
		t.Fatalf("unexpected finalized summary: %+v", sum)
	}
	if PollCount() != 2 || len(ListPolls(0, 10)) != 2 {
		t.Fatalf("unexpected PollCount/ListPolls")
	}
}

func TestRenderSanitizationAndPaginationBounds(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	resetCouncilForTest(admin)
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(admin))

	// Create 25 members and 25 polls; poll 25 carries markdown/XSS injection payloads.
	for i := 0; i < 25; i++ {
		AddMember(cross(cur), testutils.TestAddress("m"+strconv.Itoa(i)))
	}
	for i := 0; i < 24; i++ {
		CreatePoll(cross(cur), "Poll "+strconv.Itoa(i), "Desc", []string{"Yes", "No"}, 500, 510, 520, 1)
	}

	evilTitle := "[click](javascript:alert(1)) `break`"
	evilDesc := "# Fake Heading\n[xss](javascript:alert(2)) <gno-button/>"
	evilOpt := "[opt](https://evil.test) `x`"
	evilID := CreatePoll(cross(cur), evilTitle, evilDesc, []string{evilOpt, "Safe"}, 500, 510, 520, 1)

	// Home render bounds to 20 polls and escapes Title.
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

	// Members render bounds to 20 members.
	memView := Render("members")
	if !strings.Contains(memView, "Showing first 20 of 25 members.") {
		t.Fatalf("members render missing pagination notice:\n%s", memView)
	}

	// Detail render escapes Title, Description, Options, and unknown path.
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

	// ListMembers / ListPolls cap at MaxPageSize even when count > MaxPageSize.
	if got := ListMembers(0, MaxPageSize+100); len(got) != 25 {
		t.Fatalf("ListMembers len = %d, want 25", len(got))
	}
	if got := ListPolls(0, MaxPageSize+100); len(got) != 25 {
		t.Fatalf("ListPolls len = %d, want 25", len(got))
	}
}

func TestEndToEndCouncilFlowAndRender(cur realm, t *testing.T) {
	deployer := address("g1wymu47drhr0kuq2098m792lytgtj2nyx77yrsm")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	resetCouncilForTest(deployer)
	testing.SetHeight(100)

	testing.SetRealm(testing.NewUserRealm(deployer))
	AddMember(cross(cur), alice)
	AddMember(cross(cur), bob)

	pollID := CreatePoll(
		cross(cur),
		"Release Council Vote",
		"Approve v1.0 release",
		[]string{"Approve", "Reject"},
		100,
		105,
		110,
		2,
	)
	if pollID != "0000001" {
		t.Fatalf("pollID = %q, want 0000001", pollID)
	}

	hAlice := mustCommitment(t, Domain(), pollID, alice, 0, "alice-salt-99")
	hBob := mustCommitment(t, Domain(), pollID, bob, 0, "bob-salt-0099")

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), pollID, hAlice)
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), pollID, hBob)

	// Owner removes Bob before reveal; Bob retains reveal rights for his existing commit.
	testing.SetRealm(testing.NewUserRealm(deployer))
	RemoveMember(cross(cur), bob)
	if IsMember(bob) {
		t.Fatalf("expected Bob to be removed from allowlist")
	}

	// Reveal window [105, 110).
	testing.SetHeight(105)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealVote(cross(cur), pollID, 0, "alice-salt-99")
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), pollID, 0, "bob-salt-0099")

	// Finalize after RevealEndHeight as non-owner Carol.
	testing.SetHeight(110)
	testing.SetRealm(testing.NewUserRealm(carol))
	sum := FinalizePoll(cross(cur), pollID)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[0] != 2 || len(sum.WinningIndices) != 1 || sum.WinningIndices[0] != 0 {
		t.Fatalf("unexpected summary: %+v", sum)
	}

	wantRender := "# Release Council Vote\n\n" +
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
		"Approve v1\\.0 release\n\n" +
		"## Options\n\n" +
		"0. Approve — 2 votes\n" +
		"1. Reject — 0 votes\n\n" +
		"## Finalized Result\n\n" +
		"- Tallied At Height: 110\n" +
		"- Quorum Met: true\n" +
		"- Winners: Approve\n\n" +
		"[Back to Council](/r/nym-sealedvote001/council/v1)\n"

	gotRender := Render(pollID)
	if gotRender != wantRender {
		t.Fatalf("Render(pollID) mismatch:\n--- got ---\n%s\n--- want ---\n%s", gotRender, wantRender)
	}
}

func TestCreatePollDelimitedValidationAndFlow(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")

	resetCouncilForTest(admin)
	testing.SetHeight(700)

	// Unauthorized caller is rejected before option parsing.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePollDelimited(cross(cur), "P1", "D", "Yes|No", "|", 700, 710, 720, 1)
	})
	assertPanicsContains(t, ownable.ErrUnauthorized.Error(), func() {
		CreatePollDelimited(cross(cur), "P1", "D", "Yes|No", "bad-delim", 700, 710, 720, 1)
	})

	testing.SetRealm(testing.NewUserRealm(admin))
	AddMember(cross(cur), alice)
	AddMember(cross(cur), bob)

	// Invalid delimiters rejected.
	for _, badDelim := range []string{"", " ", "\t", "\r", "::", "||", "abc", "\x00"} {
		assertPanicsContains(t, ErrInvalidDelimiter.Error(), func() {
			CreatePollDelimited(cross(cur), "Bad Delim", "Desc", "Yes|No", badDelim, 700, 710, 720, 1)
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
		{"Yes||No", "|"},
		{"|Yes|No", "|"},
		{"Yes|No|", "|"},
		{"Yes|   |No", "|"},
		{"Yes|Yes", "|"},
		{" Yes |Yes", "|"},
		{strings.Repeat("x", sealedballot.MaxOptionLen+1) + "|No", "|"},
		{tooManyStr, "|"},
		{oversizedStr, "|"},
	}
	for _, tc := range invalidCases {
		assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
			CreatePollDelimited(cross(cur), "Invalid", "Desc", tc.opts, tc.delim, 700, 710, 720, 1)
		})
	}

	// Existing poll validation rules still enforced.
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePollDelimited(cross(cur), "   ", "Desc", "Yes|No", "|", 700, 710, 720, 1)
	})
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePollDelimited(cross(cur), "Past", "Desc", "Yes|No", "|", 699, 710, 720, 1)
	})
	assertPanicsContains(t, sealedballot.ErrInvalidPollConfig.Error(), func() {
		CreatePollDelimited(cross(cur), "BadWindow", "Desc", "Yes|No", "|", 700, 700, 720, 1)
	})

	// Valid delimited options across all supported delimiters (|, ;, ,, \n) and max 32 boundary.
	idPipe := CreatePollDelimited(cross(cur), "Pipe Vote", "Use |", " Approve | Reject | Abstain ", "|", 700, 705, 710, 2)
	idSemi := CreatePollDelimited(cross(cur), "Semi Vote", "Use ;", "Alpha;Beta", ";", 700, 705, 710, 1)
	idComma := CreatePollDelimited(cross(cur), "Comma Vote", "Use ,", "One,Two", ",", 700, 705, 710, 1)
	idNewline := CreatePollDelimited(cross(cur), "Line Vote", "Use LF", "First\nSecond", "\n", 700, 705, 710, 1)
	idMax := CreatePollDelimited(cross(cur), "Max 32", "Boundary", maxAllowedStr, "|", 700, 705, 710, 1)

	if sum, ok := GetPoll(idPipe); !ok || len(sum.Options) != 3 || sum.Options[0] != "Approve" || sum.Options[1] != "Reject" || sum.Options[2] != "Abstain" {
		t.Fatalf("unexpected pipe poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idSemi); !ok || len(sum.Options) != 2 || sum.Options[0] != "Alpha" || sum.Options[1] != "Beta" {
		t.Fatalf("unexpected semicolon poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idComma); !ok || len(sum.Options) != 2 || sum.Options[0] != "One" || sum.Options[1] != "Two" {
		t.Fatalf("unexpected comma poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idNewline); !ok || len(sum.Options) != 2 || sum.Options[0] != "First" || sum.Options[1] != "Second" {
		t.Fatalf("unexpected newline poll summary: ok=%v sum=%+v", ok, sum)
	}
	if sum, ok := GetPoll(idMax); !ok || len(sum.Options) != sealedballot.MaxOptions {
		t.Fatalf("unexpected max-options poll summary: ok=%v len=%d", ok, len(sum.Options))
	}

	// End-to-end sealed vote on delimited poll idPipe.
	hAlice := mustCommitment(t, Domain(), idPipe, alice, 0, "alice-delim-01")
	hBob := mustCommitment(t, Domain(), idPipe, bob, 2, "bob-delim-0002")

	testing.SetRealm(testing.NewUserRealm(alice))
	CommitVote(cross(cur), idPipe, hAlice)
	testing.SetRealm(testing.NewUserRealm(bob))
	CommitVote(cross(cur), idPipe, hBob)

	testing.SetHeight(705)
	testing.SetRealm(testing.NewUserRealm(alice))
	RevealVote(cross(cur), idPipe, 0, "alice-delim-01")
	testing.SetRealm(testing.NewUserRealm(bob))
	RevealVote(cross(cur), idPipe, 2, "bob-delim-0002")

	testing.SetHeight(710)
	sum := FinalizePoll(cross(cur), idPipe)
	if !sum.Finalized || !sum.QuorumMet || sum.Counts[0] != 1 || sum.Counts[2] != 1 || len(sum.WinningIndices) != 2 {
		t.Fatalf("unexpected finalized summary on delimited poll: %+v", sum)
	}
}
