package govscope

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	initObservedInitialized bool
	initObservedOwner       address
)

func init() {
	initObservedInitialized = initialized
	if owner != nil {
		initObservedOwner = owner.Owner()
	}
}

func resetUninitializedForTest() {
	initialized = false
	owner = nil
	daoConfig = DAOConfig{}
	realmPkgPath = "gno.land/r/nym-sealedvote001/govscope/v0"
	nextProposalSeq = seqid.ID(0)
	proposals = avl.Tree{}
	proposalsByCode = avl.Tree{}
	votesByProposal = avl.Tree{}
	voterHistory = avl.Tree{}
	delegates = avl.Tree{}
	curators = avl.Tree{}
	verifiedDelegateCount = 0
}

func resetGovScopeForTest(admin address, dataMode string, allowOpen bool) {
	resetUninitializedForTest()
	owner = ownable.NewWithAddress(admin)
	daoConfig = defaultDAOConfig()
	daoConfig.DataMode = dataMode
	daoConfig.AllowOpenProposals = allowOpen
	initialized = true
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
	var got string
	switch v := val.(type) {
	case error:
		got = v.Error()
	case string:
		got = v
	default:
		got = "unknown panic"
	}
	if !strings.Contains(got, wantSubstr) {
		t.Fatalf("panic %q does not contain %q", got, wantSubstr)
	}
}

func createSampleProposal(
	cur realm,
	code string,
	startHeight int64,
	endHeight int64,
	quorum uint64,
	originKind string,
) string {
	return CreateProposal(
		cur,
		code,
		"Treasury Guardrail "+code,
		CategoryGovernance,
		"Summary for "+code,
		"Body for "+code,
		"250,000 GNOT",
		startHeight,
		endHeight,
		quorum,
		originKind,
		"",
		"",
		"",
		"",
	)
}

func TestFailClosedUninitializedAndNonUserCalls(cur realm, t *testing.T) {
	if initObservedInitialized || initObservedOwner != "" {
		t.Fatalf("expected uninitialized package state under gno test empty OriginCaller")
	}

	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")

	resetUninitializedForTest()
	testing.SetHeight(100)
	testing.SetRealm(testing.NewUserRealm(alice))

	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		createSampleProposal(cross(cur), "GIP-0", 100, 110, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		CastVote(cross(cur), "0000001", ChoiceFor, "test")
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		FinalizeProposal(cross(cur), "0000001")
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		RegisterDelegate(cross(cur), "alice.gno", "Risk", "Statement", "https://example.org/proof")
	})
	assertPanicsContains(t, ErrUninitialized.Error(), func() {
		SetDAOConfig(cross(cur), "X", DataModeLiveGovernance, 2, 5, 100, true)
	})

	// Intermediary code realm cannot spoof admin or voter even when OriginCaller matches EOA.
	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetRealm(testing.NewUserRealm(admin))
	pid := createSampleProposal(cross(cur), "GIP-1", 100, 120, 1, OriginRealmNative)

	testing.SetOriginCaller(admin)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/relay"))
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		AddCurator(cross(cur), alice)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		createSampleProposal(cross(cur), "GIP-2", 100, 120, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		CastVote(cross(cur), pid, ChoiceFor, "relayed")
	})
	assertPanicsContains(t, ErrNonUserCaller.Error(), func() {
		RegisterDelegate(cross(cur), "relayed", "Role", "Stmt", "ref")
	})
}

func TestConfigCuratorsAndOwnershipTransfer(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	curator := testutils.TestAddress("curator")
	alice := testutils.TestAddress("alice")
	newAdmin := testutils.TestAddress("newadmin")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(200)

	// Non-owner cannot change config or manage curators.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		SetDAOConfig(cross(cur), "GovScope Live", DataModeLiveGovernance, 2, 5, 1000, false)
	})
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		AddCurator(cross(cur), curator)
	})
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		TransferOwnership(cross(cur), alice)
	})

	// Owner tightens proposal creation to owner/curators only and assigns a curator.
	testing.SetRealm(testing.NewUserRealm(admin))
	SetDAOConfig(cross(cur), "GovScope Live", DataModeLiveGovernance, 2, 5, 1000, false)
	AddCurator(cross(cur), curator)
	assertPanicsContains(t, ErrCuratorExists.Error(), func() {
		AddCurator(cross(cur), curator)
	})
	if !IsCurator(curator) || IsCurator(alice) {
		t.Fatalf("unexpected IsCurator state")
	}

	// Non-curator user rejected when AllowOpenProposals is false.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		createSampleProposal(cross(cur), "GIP-10", 200, 210, 2, OriginRealmNative)
	})

	// Curator can create proposal when AllowOpenProposals is false.
	testing.SetRealm(testing.NewUserRealm(curator))
	pid := createSampleProposal(cross(cur), "GIP-10", 200, 210, 2, OriginRealmNative)
	if pid == "" {
		t.Fatalf("expected non-empty proposal ID")
	}

	// Owner removes curator and transfers ownership.
	testing.SetRealm(testing.NewUserRealm(admin))
	RemoveCurator(cross(cur), curator)
	if IsCurator(curator) {
		t.Fatalf("expected curator removal")
	}
	assertPanicsContains(t, ErrCuratorNotFound.Error(), func() {
		RemoveCurator(cross(cur), curator)
	})

	TransferOwnership(cross(cur), newAdmin)
	info := GetDAOInfo()
	if info.Owner != newAdmin || info.Config.DataMode != DataModeLiveGovernance {
		t.Fatalf("unexpected DAOInfo after ownership/config update: %+v", info)
	}
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		AddCurator(cross(cur), curator)
	})
	testing.SetRealm(testing.NewUserRealm(newAdmin))
	AddCurator(cross(cur), curator)
}

func TestDataIntegrityAndSourceVerification(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	curator := testutils.TestAddress("curator")
	alice := testutils.TestAddress("alice")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(300)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddCurator(cross(cur), curator)

	// External proposal without external ID fails creation.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		CreateProposal(
			cross(cur), "EXT-0", "External Test", CategoryEcosystem, "Sum", "Body", "",
			300, 310, 1, OriginExternalReference, "eip155:1", "0xdao", "", "https://snapshot.org/#/p/1",
		)
	})

	// Invalid reference URL scheme (javascript:) fails creation.
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		CreateProposal(
			cross(cur), "EXT-BADURL", "Bad URL", CategoryEcosystem, "Sum", "Body", "",
			300, 310, 1, OriginExternalReference, "eip155:1", "0xdao", "prop-1", "javascript:alert(1)",
		)
	})

	// Demo seed and realm-native proposals start unverified and cannot be promoted as external verified DAO data.
	demoID := createSampleProposal(cross(cur), "DEMO-1", 300, 310, 1, OriginDemoSeed)
	nativeID := createSampleProposal(cross(cur), "NAT-1", 300, 310, 1, OriginRealmNative)

	// External proposal without contract or reference URL also starts unverified and cannot be verified without evidence.
	extNoEvidenceID := CreateProposal(
		cross(cur), "EXT-NOEV", "External No Evidence", CategoryProtocol, "Sum", "Body", "",
		300, 310, 1, OriginExternalReference, "eip155:1", "", "GIP-404", "",
	)
	extValidID := CreateProposal(
		cross(cur), "EXT-1", "External Verified Target", CategoryTreasury, "Sum", "Body", "50,000 USDC",
		300, 310, 1, OriginExternalReference, "eip155:1", "0xGovernanceContract", "GIP-105", "https://example.org/proposals/105",
	)

	// External proposal always starts unverified even when created with valid URL + contract.
	gotExt, ok := GetProposal(extValidID)
	if !ok || gotExt.Source.VerificationStatus != VerifyStatusUnverified {
		t.Fatalf("expected external proposal to start unverified, got %+v", gotExt.Source)
	}

	// Non-curator cannot verify.
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		VerifyProposalSource(cross(cur), extValidID, "self verify attempt")
	})

	// Curator cannot verify demo, realm-native, or evidence-less external proposals.
	testing.SetRealm(testing.NewUserRealm(curator))
	assertPanicsContains(t, ErrSourceNotVerifiable.Error(), func() {
		VerifyProposalSource(cross(cur), demoID, "cannot verify demo")
	})
	assertPanicsContains(t, ErrSourceNotVerifiable.Error(), func() {
		VerifyProposalSource(cross(cur), nativeID, "cannot verify native")
	})
	assertPanicsContains(t, ErrSourceNotVerifiable.Error(), func() {
		VerifyProposalSource(cross(cur), extNoEvidenceID, "missing evidence")
	})

	// Curator verifies valid external reference proposal.
	VerifyProposalSource(cross(cur), extValidID, "Verified against snapshot & governor tx")
	gotExt, _ = GetProposal(extValidID)
	if gotExt.Source.VerificationStatus != VerifyStatusVerified || gotExt.Source.VerifiedBy != curator {
		t.Fatalf("expected verified external proposal, got %+v", gotExt.Source)
	}

	// Curator can revoke before finalization.
	RevokeProposalSourceVerification(cross(cur), extValidID, "Upstream reference superseded")
	gotExt, _ = GetProposal(extValidID)
	if gotExt.Source.VerificationStatus != VerifyStatusRevoked {
		t.Fatalf("expected revoked status, got %q", gotExt.Source.VerificationStatus)
	}
}

func TestOneAddressOneVoteAndDuplicatePrevention(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")
	bob := testutils.TestAddress("bob")
	carol := testutils.TestAddress("carol")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(400)

	testing.SetRealm(testing.NewUserRealm(admin))
	pid := createSampleProposal(cross(cur), "GIP-101", 405, 420, 3, OriginRealmNative)

	// Cannot vote before StartHeight.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrVotingNotOpen.Error(), func() {
		CastVote(cross(cur), pid, ChoiceFor, "too early")
	})

	// Voting opens at height 405.
	testing.SetHeight(405)
	CastVote(cross(cur), pid, ChoiceFor, "Supports budget controls")

	// Duplicate vote by same address rejected even with different choice.
	assertPanicsContains(t, ErrAlreadyVoted.Error(), func() {
		CastVote(cross(cur), pid, ChoiceAgainst, "changed mind")
	})

	// Invalid choice rejected.
	testing.SetRealm(testing.NewUserRealm(bob))
	assertPanicsContains(t, ErrInvalidChoice.Error(), func() {
		CastVote(cross(cur), pid, "veto", "bad choice")
	})
	CastVote(cross(cur), pid, ChoiceAgainst, "Opposes spend")

	testing.SetRealm(testing.NewUserRealm(carol))
	CastVote(cross(cur), pid, ChoiceAbstain, "Neutral")

	snap, ok := GetProposalByCode("GIP-101")
	if !ok {
		t.Fatalf("GetProposalByCode failed")
	}
	if snap.VotingPowerMode != VotingPowerModeOneAddressOneVote ||
		snap.ForCount != 1 || snap.ForWeight != 1 ||
		snap.AgainstCount != 1 || snap.AgainstWeight != 1 ||
		snap.AbstainCount != 1 || snap.AbstainWeight != 1 ||
		snap.TotalVotes != 3 || !snap.QuorumMet || snap.Status != StatusActive {
		t.Fatalf("unexpected tally snapshot: %+v", snap)
	}

	// Half-open [StartHeight, EndHeight): at height == 420, voting is closed.
	testing.SetHeight(420)
	assertPanicsContains(t, ErrVotingNotOpen.Error(), func() {
		testing.SetRealm(testing.NewUserRealm(admin))
		CastVote(cross(cur), pid, ChoiceFor, "late vote")
	})

	// GetVote & GetVoterHistory defensive snapshot check.
	vRec, found := GetVote(pid, alice)
	if !found || vRec.Weight != 1 || vRec.Choice != ChoiceFor || vRec.IsVerifiedDelegateAtVote {
		t.Fatalf("unexpected vote record: %+v", vRec)
	}
	hist := GetVoterHistory(alice, 0, 10)
	if len(hist) != 1 || hist[0].ProposalID != pid {
		t.Fatalf("unexpected voter history: %+v", hist)
	}
}

func TestFinalizationOutcomesAndImmutability(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	v1 := testutils.TestAddress("v1")
	v2 := testutils.TestAddress("v2")
	v3 := testutils.TestAddress("v3")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(500)
	testing.SetRealm(testing.NewUserRealm(admin))

	// 1) Passed via abstain pushing participation over quorum (quorum=3: 1 For, 0 Against, 2 Abstain).
	pPassed := CreateProposal(
		cross(cur), "OUT-PASS", "Pass Case", CategoryGovernance, "Sum", "Body", "",
		500, 510, 3, OriginExternalReference, "eip155:1", "0xdao", "E-1", "https://example.org/e1",
	)
	// 2) Quorum failed (quorum=3: 2 For, 0 Against).
	pQuorumFail := createSampleProposal(cross(cur), "OUT-QFAIL", 500, 510, 3, OriginRealmNative)
	// 3) Tied (quorum=2: 1 For, 1 Against).
	pTied := createSampleProposal(cross(cur), "OUT-TIE", 500, 510, 2, OriginRealmNative)
	// 4) Defeated (quorum=2: 1 For, 2 Against).
	pDefeated := createSampleProposal(cross(cur), "OUT-DEF", 500, 510, 2, OriginRealmNative)

	testing.SetHeight(502)
	testing.SetRealm(testing.NewUserRealm(v1))
	CastVote(cross(cur), pPassed, ChoiceFor, "")
	CastVote(cross(cur), pQuorumFail, ChoiceFor, "")
	CastVote(cross(cur), pTied, ChoiceFor, "")
	CastVote(cross(cur), pDefeated, ChoiceFor, "")

	testing.SetRealm(testing.NewUserRealm(v2))
	CastVote(cross(cur), pPassed, ChoiceAbstain, "")
	CastVote(cross(cur), pQuorumFail, ChoiceFor, "")
	CastVote(cross(cur), pTied, ChoiceAgainst, "")
	CastVote(cross(cur), pDefeated, ChoiceAgainst, "")

	testing.SetRealm(testing.NewUserRealm(v3))
	CastVote(cross(cur), pPassed, ChoiceAbstain, "")
	CastVote(cross(cur), pDefeated, ChoiceAgainst, "")

	// Premature finalization before EndHeight panics.
	testing.SetHeight(509)
	assertPanicsContains(t, ErrVotingStillOpen.Error(), func() {
		FinalizeProposal(cross(cur), pPassed)
	})

	// EndHeight reached -> finalize all 4.
	testing.SetHeight(510)
	sPass := FinalizeProposal(cross(cur), pPassed)
	sQFail := FinalizeProposal(cross(cur), pQuorumFail)
	sTie := FinalizeProposal(cross(cur), pTied)
	sDef := FinalizeProposal(cross(cur), pDefeated)

	if sPass.Status != StatusPassed || !sPass.Finalized || !sPass.QuorumMet {
		t.Fatalf("expected StatusPassed, got %+v", sPass)
	}
	if sQFail.Status != StatusQuorumFailed || sQFail.QuorumMet {
		t.Fatalf("expected StatusQuorumFailed, got %+v", sQFail)
	}
	if sTie.Status != StatusTied || !sTie.QuorumMet {
		t.Fatalf("expected StatusTied, got %+v", sTie)
	}
	if sDef.Status != StatusDefeated || !sDef.QuorumMet {
		t.Fatalf("expected StatusDefeated, got %+v", sDef)
	}

	// Double finalization & post-finalization source modification blocked.
	assertPanicsContains(t, ErrProposalFinalized.Error(), func() {
		FinalizeProposal(cross(cur), pPassed)
	})
	testing.SetRealm(testing.NewUserRealm(admin))
	assertPanicsContains(t, ErrProposalFinalized.Error(), func() {
		VerifyProposalSource(cross(cur), pPassed, "post-finalize change blocked")
	})
	assertPanicsContains(t, ErrProposalFinalized.Error(), func() {
		RevokeProposalSourceVerification(cross(cur), pPassed, "post-finalize revoke blocked")
	})
}

func TestDelegateRegistrationVsVerification(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	curator := testutils.TestAddress("curator")
	alice := testutils.TestAddress("alice")
	plainVoter := testutils.TestAddress("plainvoter")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(600)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddCurator(cross(cur), curator)
	pid := createSampleProposal(cross(cur), "DEL-1", 600, 620, 1, OriginRealmNative)

	// Casting a vote does NOT register or verify the voter as a delegate.
	testing.SetRealm(testing.NewUserRealm(plainVoter))
	CastVote(cross(cur), pid, ChoiceFor, "plain voter rationale")
	if _, exists := GetDelegate(plainVoter); exists {
		t.Fatalf("casting vote must not create DelegateProfile")
	}
	info := GetDAOInfo()
	if info.DelegateCount != 0 || info.VerifiedDelegateCount != 0 {
		t.Fatalf("expected 0 delegates after plain vote, got %+v", info)
	}

	// Alice registers without evidence: registered, unverified, cannot verify without evidence.
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterDelegate(cross(cur), "alice.gno", "Treasury Reviewer", "Focus on runway", "")
	prof, exists := GetDelegate(alice)
	if !exists || prof.RegistrationStatus != DelegateStatusRegistered || prof.VerificationStatus != VerifyStatusUnverified {
		t.Fatalf("unexpected registered delegate profile: %+v", prof)
	}

	testing.SetRealm(testing.NewUserRealm(curator))
	assertPanicsContains(t, ErrMissingEvidence.Error(), func() {
		VerifyDelegate(cross(cur), alice, "missing evidence")
	})

	// Alice updates profile with evidence, still unverified until curator verifies.
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterDelegate(cross(cur), "alice.gno", "Treasury Reviewer", "Focus on runway", "https://example.org/att/alice")
	if GetDAOInfo().VerifiedDelegateCount != 0 {
		t.Fatalf("profile update with evidence must not self-verify")
	}

	// Non-curator cannot verify delegate.
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		VerifyDelegate(cross(cur), alice, "self verify")
	})

	// Curator verifies Alice.
	testing.SetRealm(testing.NewUserRealm(curator))
	VerifyDelegate(cross(cur), alice, "Verified signature & forum handle")
	if GetDAOInfo().VerifiedDelegateCount != 1 {
		t.Fatalf("expected VerifiedDelegateCount=1")
	}

	// Vote cast while verified records IsVerifiedDelegateAtVote == true.
	testing.SetRealm(testing.NewUserRealm(alice))
	CastVote(cross(cur), pid, ChoiceFor, "Verified delegate rationale")
	vAlice, _ := GetVote(pid, alice)
	if !vAlice.IsVerifiedDelegateAtVote {
		t.Fatalf("expected IsVerifiedDelegateAtVote == true")
	}

	// Updating profile resets verification to unverified and decrements VerifiedDelegateCount.
	RegisterDelegate(cross(cur), "alice-new.gno", "Risk Lead", "Changed bio", "https://example.org/att/alice2")
	prof, _ = GetDelegate(alice)
	if prof.VerificationStatus != VerifyStatusUnverified || GetDAOInfo().VerifiedDelegateCount != 0 {
		t.Fatalf("expected verification reset on profile edit, got prof=%+v info=%+v", prof, GetDAOInfo())
	}

	// Re-verify then revoke, ensuring historical VoteRecord stays intact.
	testing.SetRealm(testing.NewUserRealm(curator))
	VerifyDelegate(cross(cur), alice, "Re-verified")
	RevokeDelegateVerification(cross(cur), alice, "Conflict of interest")
	prof, _ = GetDelegate(alice)
	if prof.VerificationStatus != VerifyStatusRevoked || GetDAOInfo().VerifiedDelegateCount != 0 {
		t.Fatalf("expected revoked status and count=0")
	}
	vAliceAfter, _ := GetVote(pid, alice)
	if !vAliceAfter.IsVerifiedDelegateAtVote {
		t.Fatalf("historical vote snapshot should preserve IsVerifiedDelegateAtVote")
	}
}

func TestBoundsPaginationJSONAndMarkdownSanitization(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(700)
	testing.SetRealm(testing.NewUserRealm(admin))

	// Input bound checks.
	tooLongTitle := strings.Repeat("A", MaxTitleLen+1)
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		CreateProposal(
			cross(cur), "BAD-LEN", tooLongTitle, CategoryGovernance, "Sum", "Body", "",
			700, 710, 1, OriginRealmNative, "", "", "", "",
		)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		CreateProposal(
			cross(cur), "BAD CODE", "Title", CategoryGovernance, "Sum", "Body", "",
			700, 710, 1, OriginRealmNative, "", "", "", "",
		)
	})

	// Malicious Markdown payload & JSON escaping characters.
	pid := CreateProposal(
		cross(cur),
		"SEC_1",
		"Title ] [bad](javascript:alert(1)) \"quote\"",
		CategorySecurity,
		"# Fake Heading\n---\nLine with \"quotes\" & <tag>",
		"Body with \\ backslash and\n---\nsetext",
		"100k",
		700,
		720,
		1,
		OriginExternalReference,
		"gno:onyx-1",
		"0xContract",
		"EXT-99",
		"https://example.org/p/99",
	)

	// Duplicate proposal code rejected.
	assertPanicsContains(t, ErrDuplicateProposalCode.Error(), func() {
		createSampleProposal(cross(cur), "SEC_1", 700, 720, 1, OriginRealmNative)
	})

	// Voter with table-pipe injection in rationale & delegate with pipe injection.
	testing.SetRealm(testing.NewUserRealm(alice))
	RegisterDelegate(cross(cur), "a|b", "Role|X", "Stmt", "ev|1")
	CastVote(cross(cur), pid, ChoiceFor, "Vote | cell break `code`")

	// Pagination bounds.
	if got := ListProposals(-1, 5); got != nil {
		t.Fatalf("expected nil on negative offset")
	}
	if got := ListProposals(0, 0); got != nil {
		t.Fatalf("expected nil on zero count")
	}
	if got := ListProposals(0, MaxPageSize+20); len(got) != 1 {
		t.Fatalf("expected 1 proposal returned, got %d", len(got))
	}
	_ = runtime.ChainHeight()

	// Markdown sanitization checks.
	propView := Render("proposal/" + pid)
	if strings.Contains(propView, "[bad](javascript:") || !strings.Contains(propView, `\[bad\]\(javascript:alert\(1\)\)`) {
		t.Fatalf("expected escaped markdown link in rendered proposal title: %s", propView)
	}
	if !strings.Contains(propView, "\\# Fake Heading") {
		t.Fatalf("expected escaped heading in summary block, got: %s", propView)
	}
	if !strings.Contains(propView, "Vote \\| cell break") {
		t.Fatalf("expected escaped pipe in vote rationale table cell, got: %s", propView)
	}
	delView := Render("delegates")
	if !strings.Contains(delView, "a\\|b") {
		t.Fatalf("expected escaped pipe in delegates table, got: %s", delView)
	}
	missingView := Render("proposal/bad`code`")
	if !strings.Contains(missingView, "Proposal Not Found") {
		t.Fatalf("unexpected missing proposal view: %s", missingView)
	}

	// Deterministic JSON checks.
	infoJSON := GetDAOInfoJSON()
	if !strings.Contains(infoJSON, `"votingPowerMode":"one_address_one_vote"`) ||
		!strings.Contains(infoJSON, `"dataMode":"sandbox_demo"`) {
		t.Fatalf("unexpected GetDAOInfoJSON: %s", infoJSON)
	}
	propJSON := GetProposalJSON(pid)
	if !strings.Contains(propJSON, `\"quote\"`) || !strings.Contains(propJSON, `\u003ctag\u003e`) || !strings.Contains(propJSON, `\\ backslash`) {
		t.Fatalf("unexpected JSON escaping in GetProposalJSON: %s", propJSON)
	}
	if GetProposalJSON("missing") != "null" {
		t.Fatalf("expected null for missing GetProposalJSON")
	}
	votesJSON := ListProposalVotesJSON(pid, 0, 10)
	if !strings.Contains(votesJSON, `"weight":1`) {
		t.Fatalf("unexpected ListProposalVotesJSON: %s", votesJSON)
	}
	delJSON := ListDelegatesJSON(0, 10)
	if !strings.Contains(delJSON, `"verificationStatus":"unverified"`) {
		t.Fatalf("unexpected ListDelegatesJSON: %s", delJSON)
	}
}

func TestStage2BDefaultConfigQuorumAndWindowBounds(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	alice := testutils.TestAddress("alice")

	// Default config must disable open proposal creation.
	def := defaultDAOConfig()
	if def.AllowOpenProposals || def.DataMode != DataModeSandboxDemo {
		t.Fatalf("expected AllowOpenProposals=false and DataModeSandboxDemo by default, got %+v", def)
	}

	resetUninitializedForTest()
	owner = ownable.NewWithAddress(admin)
	daoConfig = defaultDAOConfig()
	initialized = true
	testing.SetHeight(800)

	// Non-owner/non-curator rejected under default config.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrUnauthorized.Error(), func() {
		createSampleProposal(cross(cur), "DEF-1", 800, 810, 1, OriginRealmNative)
	})

	// Quorum bounds in SetDAOConfig and CreateProposal.
	testing.SetRealm(testing.NewUserRealm(admin))
	assertPanicsContains(t, ErrInvalidConfig.Error(), func() {
		SetDAOConfig(cross(cur), "GovScope", DataModeSandboxDemo, 0, MinVotingBlocks, MaxVotingBlocks, true)
	})
	assertPanicsContains(t, ErrInvalidConfig.Error(), func() {
		SetDAOConfig(cross(cur), "GovScope", DataModeSandboxDemo, MaxVotesPerProposal+1, MinVotingBlocks, MaxVotingBlocks, true)
	})
	SetDAOConfig(cross(cur), "GovScope", DataModeSandboxDemo, MaxVotesPerProposal, MinVotingBlocks, MaxVotingBlocks, true)

	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "Q-OVER", 800, 810, MaxVotesPerProposal+1, OriginRealmNative)
	})
	pidMaxQ := createSampleProposal(cross(cur), "Q-MAX", 800, 810, MaxVotesPerProposal, OriginRealmNative)
	if got, ok := GetProposal(pidMaxQ); !ok || got.QuorumThreshold != MaxVotesPerProposal {
		t.Fatalf("expected QuorumThreshold=%d, got %+v", MaxVotesPerProposal, got)
	}

	// Explicit endHeight <= startHeight and duration/start-delay boundaries.
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-EQ", 800, 800, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-LT", 805, 800, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-NEG", 800, -9223372036854775808, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-SHORT", 800, 800+MinVotingBlocks-1, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-LONG", 800, 800+MaxVotingBlocks+1, 1, OriginRealmNative)
	})
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "WIN-DELAY", 800+MaxStartDelay+1, 800+MaxStartDelay+1+MinVotingBlocks, 1, OriginRealmNative)
	})
}

func TestStage2BProvenanceAndCaseInsensitiveCodes(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	curator := testutils.TestAddress("curator")
	alice := testutils.TestAddress("alice")

	resetGovScopeForTest(admin, DataModeLiveGovernance, true)
	testing.SetHeight(900)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddCurator(cross(cur), curator)

	// OriginDemoSeed must be rejected in DataModeLiveGovernance.
	testing.SetRealm(testing.NewUserRealm(alice))
	assertPanicsContains(t, ErrInvalidProposal.Error(), func() {
		createSampleProposal(cross(cur), "LIVE-DEMO", 900, 910, 1, OriginDemoSeed)
	})

	// OriginRealmNative forces OriginChain = "gno:" + runtime.ChainID().
	nativeID := CreateProposal(
		cross(cur), "GIP-Case1", "Native Force Chain", CategoryProtocol, "Sum", "Body", "",
		900, 910, 1, OriginRealmNative, "ethereum:mainnet", "", "", "",
	)
	nativeSnap, ok := GetProposal(nativeID)
	wantChain := "gno:" + runtime.ChainID()
	if !ok || nativeSnap.Source.OriginChain != wantChain {
		t.Fatalf("expected forced OriginChain %q, got %q", wantChain, nativeSnap.Source.OriginChain)
	}

	// Case-insensitive proposal code uniqueness and lookup.
	assertPanicsContains(t, ErrDuplicateProposalCode.Error(), func() {
		createSampleProposal(cross(cur), "gip-case1", 900, 910, 1, OriginRealmNative)
	})
	byMixed, found := GetProposalByCode("gIp-cAsE1")
	if !found || byMixed.ID != nativeID || byMixed.Code != "GIP-Case1" {
		t.Fatalf("expected case-insensitive lookup to preserve Code GIP-Case1, got %+v", byMixed)
	}
	if !strings.Contains(GetProposalByCodeJSON("gip-case1"), `"code":"GIP-Case1"`) {
		t.Fatalf("unexpected GetProposalByCodeJSON: %s", GetProposalByCodeJSON("gip-case1"))
	}
	if GetProposalByCodeJSON(" ") != "null" || GetProposalByCodeJSON("missing") != "null" {
		t.Fatalf("expected null for empty/missing GetProposalByCodeJSON")
	}

	// External proposal without OriginChain cannot be verified.
	extNoChainID := CreateProposal(
		cross(cur), "EXT-NOCHAIN", "Missing Origin Chain", CategoryEcosystem, "Sum", "Body", "",
		900, 910, 1, OriginExternalReference, "", "", "EXT-77", "https://example.org/p/77",
	)
	testing.SetRealm(testing.NewUserRealm(curator))
	assertPanicsContains(t, ErrSourceNotVerifiable.Error(), func() {
		VerifyProposalSource(cross(cur), extNoChainID, "cannot verify without origin chain")
	})

	// RevokeProposalSourceVerification rejects non-external proposals.
	assertPanicsContains(t, ErrSourceNotVerifiable.Error(), func() {
		RevokeProposalSourceVerification(cross(cur), nativeID, "cannot revoke native")
	})
}

func TestStage2BPaginationReverseCuratorsHistoryAndRenderRoutes(cur realm, t *testing.T) {
	admin := testutils.TestAddress("admin")
	c1 := testutils.TestAddress("curator1")
	c2 := testutils.TestAddress("curator2")
	alice := testutils.TestAddress("alice")

	resetGovScopeForTest(admin, DataModeSandboxDemo, true)
	testing.SetHeight(1000)

	testing.SetRealm(testing.NewUserRealm(admin))
	AddCurator(cross(cur), c1)
	AddCurator(cross(cur), c2)
	if curators := ListCurators(0, 10); len(curators) != 2 {
		t.Fatalf("expected 2 curators, got %d", len(curators))
	}
	curJSON := ListCuratorsJSON(0, 10)
	if !strings.Contains(curJSON, c1.String()) || !strings.Contains(curJSON, c2.String()) {
		t.Fatalf("unexpected ListCuratorsJSON: %s", curJSON)
	}

	// Create MaxPageSize + 5 proposals to verify page cap and reverse order.
	total := MaxPageSize + 5
	var firstIDs [3]string
	for i := 1; i <= total; i++ {
		pid := createSampleProposal(cross(cur), "PROP-"+strconv.Itoa(i), 1000, 1010, 1, OriginRealmNative)
		if i <= 3 {
			firstIDs[i-1] = pid
		}
	}

	fwdPage := ListProposals(0, MaxPageSize+25)
	if len(fwdPage) != MaxPageSize || fwdPage[0].Code != "PROP-1" || fwdPage[MaxPageSize-1].Code != "PROP-50" {
		t.Fatalf("unexpected forward capped page: len=%d first=%s", len(fwdPage), fwdPage[0].Code)
	}
	if tail := ListProposals(MaxPageSize, 20); len(tail) != 5 || tail[0].Code != "PROP-51" || tail[4].Code != "PROP-55" {
		t.Fatalf("unexpected forward tail page: len=%d", len(tail))
	}

	revPage := ListProposalsReverse(0, MaxPageSize+25)
	if len(revPage) != MaxPageSize || revPage[0].Code != "PROP-55" || revPage[MaxPageSize-1].Code != "PROP-6" {
		t.Fatalf("unexpected reverse capped page: len=%d first=%s", len(revPage), revPage[0].Code)
	}
	if revTail := ListProposalsReverse(MaxPageSize, 20); len(revTail) != 5 || revTail[0].Code != "PROP-5" || revTail[4].Code != "PROP-1" {
		t.Fatalf("unexpected reverse tail page: len=%d", len(revTail))
	}
	if ListProposalsReverse(-1, 5) != nil || ListProposalsReverseJSON(-1, 5) != "[]" {
		t.Fatalf("expected empty reverse page on negative offset")
	}
	revJSON := ListProposalsReverseJSON(0, 2)
	if idx55, idx54 := strings.Index(revJSON, `"code":"PROP-55"`), strings.Index(revJSON, `"code":"PROP-54"`); idx55 < 0 || idx54 <= idx55 {
		t.Fatalf("expected PROP-55 before PROP-54 in ListProposalsReverseJSON: %s", revJSON)
	}

	// Multi-proposal GetVoterHistory, GetVoteJSON, and GetDelegateJSON checks.
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < 3; i++ {
		CastVote(cross(cur), firstIDs[i], ChoiceFor, "Vote "+strconv.Itoa(i))
	}
	if h1 := GetVoterHistory(alice, 0, 2); len(h1) != 2 {
		t.Fatalf("expected 2 history items on page 1, got %d", len(h1))
	}
	if hJSON := GetVoterHistoryJSON(alice, 2, 2); !strings.Contains(hJSON, firstIDs[2]) {
		t.Fatalf("unexpected GetVoterHistoryJSON page 2: %s", hJSON)
	}
	if GetVoteJSON(firstIDs[0], admin) != "null" || !strings.Contains(GetVoteJSON(firstIDs[0], alice), `"choice":"for"`) {
		t.Fatalf("unexpected GetVoteJSON results")
	}
	if GetDelegateJSON(alice) != "null" {
		t.Fatalf("expected null GetDelegateJSON for unregistered voter")
	}

	// Unknown Render routes.
	if got := Render("unknown"); !strings.Contains(got, "Unknown GovScope route") {
		t.Fatalf("unexpected Render(unknown): %s", got)
	}
	if got := Render("proposal/"); !strings.Contains(got, "Proposal Not Found") {
		t.Fatalf("unexpected Render(proposal/): %s", got)
	}
}
