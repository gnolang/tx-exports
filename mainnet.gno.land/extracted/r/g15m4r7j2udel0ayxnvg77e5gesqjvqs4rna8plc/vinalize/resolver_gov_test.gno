package vinalize

import (
	"strconv"
	"strings"
	"testing"

	testutils "gno.land/p/nt/testutils/v0"

	vinalize "gno.land/p/g15m4r7j2udel0ayxnvg77e5gesqjvqs4rna8plc/vinalize"
	dao "gno.land/r/gov/dao"
	memberstore "gno.land/r/gov/dao/memberstore/v0"
	validators "gno.land/r/sys/validators/v0"

	// Deploying the loader wires the GovDAO proxy implementation and seeds
	// the member store the same way production chains bootstrap it.
	_ "gno.land/r/gov/dao/loader/v0"
)

// Member fixtures mirror the pinned GovDAO test bootstrap so probe proposals
// reach supermajority with the exact voter weights the implementation's own
// tests rely on.
var (
	govM1    = testutils.TestAddress("m1")
	govM11   = testutils.TestAddress("m1.1")
	govM111  = testutils.TestAddress("m1.1.1")
	govM1111 = testutils.TestAddress("m1.1.1.1")
	govM2    = testutils.TestAddress("m2")
	govM3    = testutils.TestAddress("m3")
)

type resolverSettlementCase struct {
	name        string
	kind        string
	target      string
	threshold   int64
	yesStake    int64
	noStake     int64
	wantOutcome vinalize.Outcome
}

func govMemberByTier(tier string) *memberstore.Member {
	tierInfo, _ := memberstore.GetTier(tier)
	return memberstore.NewMember(tierInfo.InvitationPoints)
}

func seedGovMembers(cur realm) {
	mstore := memberstore.Get(0, cur)
	mstore.DeleteAll()
	mstore.SetTier(memberstore.T1)
	mstore.SetTier(memberstore.T2)
	mstore.SetTier(memberstore.T3)
	mstore.SetMember(memberstore.T1, govM1, govMemberByTier(memberstore.T1))
	mstore.SetMember(memberstore.T1, govM11, govMemberByTier(memberstore.T1))
	mstore.SetMember(memberstore.T1, govM111, govMemberByTier(memberstore.T1))
	mstore.SetMember(memberstore.T1, govM1111, govMemberByTier(memberstore.T1))
	mstore.SetMember(memberstore.T2, govM2, govMemberByTier(memberstore.T2))
	mstore.SetMember(memberstore.T2, govM3, govMemberByTier(memberstore.T2))
}

func createGovProposal(cur realm, title string) uint64 {
	testing.SetOriginCaller(govM1)
	testing.SetRealm(testing.NewUserRealm(govM1))
	executor := dao.NewSimpleExecutor(0, cur, func(realm) error { return nil }, title)
	return uint64(dao.MustCreateProposal(cross(cur), dao.NewProposalRequest(title, "Resolver settlement probe for Vinalize.", executor)))
}

func castGovVote(cur realm, voter address, pid uint64, option string) {
	testing.SetOriginCaller(voter)
	dao.MustVoteOnProposalSimple(cross(cur), int64(pid), option)
}

func TestSettleGovResolversAgainstRealGovDAO(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	seedGovMembers(cur)

	pidAccept := createGovProposal(cur, "Vinalize accept probe")
	castGovVote(cur, govM1, pidAccept, "YES")
	castGovVote(cur, govM11, pidAccept, "YES")
	castGovVote(cur, govM2, pidAccept, "YES")
	castGovVote(cur, govM3, pidAccept, "YES")
	castGovVote(cur, govM111, pidAccept, "YES")
	if accepted := dao.ExecuteProposal(cross(cur), dao.ProposalID(int64(pidAccept))); !accepted {
		t.Fatalf("accept probe proposal %d did not pass", pidAccept)
	}

	pidDeny := createGovProposal(cur, "Vinalize deny probe")
	castGovVote(cur, govM1, pidDeny, "NO")
	castGovVote(cur, govM11, pidDeny, "NO")
	castGovVote(cur, govM2, pidDeny, "NO")
	castGovVote(cur, govM3, pidDeny, "NO")
	castGovVote(cur, govM111, pidDeny, "NO")
	castGovVote(cur, govM1111, pidDeny, "NO")
	if accepted := dao.ExecuteProposal(cross(cur), dao.ProposalID(int64(pidDeny))); accepted {
		t.Fatalf("deny probe proposal %d was accepted", pidDeny)
	}

	pidOpen := createGovProposal(cur, "Vinalize open probe")

	acceptRender := dao.Render(cross(cur), strconv.Itoa(int(pidAccept)))
	denyRender := dao.Render(cross(cur), strconv.Itoa(int(pidDeny)))
	openRender := dao.Render(cross(cur), strconv.Itoa(int(pidOpen)))
	if !strings.Contains(acceptRender, "- **PROPOSAL HAS BEEN ACCEPTED**") {
		t.Fatalf("accept probe render missing accepted line: %s", acceptRender)
	}
	if !strings.Contains(denyRender, "- **PROPOSAL HAS BEEN DENIED**") {
		t.Fatalf("deny probe render missing denied line: %s", denyRender)
	}
	if !strings.Contains(openRender, "- **Proposal is open for votes**") {
		t.Fatalf("open probe render missing open line: %s", openRender)
	}

	// Proposal frames above ran under GovDAO member realms, so the market
	// creator frame is restored before any CreateMarket, Bet, or Settle call.
	testing.SetRealm(testRealm)

	acceptTarget := strconv.Itoa(int(pidAccept))
	denyTarget := strconv.Itoa(int(pidDeny))
	openTarget := strconv.Itoa(int(pidOpen))
	missingTarget := "999999"

	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_passes", "047", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_passes", "1234567", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_passes", "12a", 0) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_passes", "", 0) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_passes", acceptTarget, 1) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "gov_denied", denyTarget, -1) })
	assertCreationPanic(t, "invalid resolver target", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "valset_count", otherAddressString, 1) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "valset_count", "", 0) })
	assertCreationPanic(t, "invalid resolver threshold", func() { CreateMarket(cross(cur), testQuestion, testHeight+1, "valset_count", "", 1001) })

	tests := []resolverSettlementCase{
		{"gov passes accepted proposal", "gov_passes", acceptTarget, 0, 7, 3, vinalize.OutcomeYes},
		{"gov passes denied proposal", "gov_passes", denyTarget, 0, 7, 3, vinalize.OutcomeNo},
		{"gov denied denied proposal", "gov_denied", denyTarget, 0, 7, 3, vinalize.OutcomeYes},
		{"gov denied accepted proposal", "gov_denied", acceptTarget, 0, 7, 3, vinalize.OutcomeNo},
		{"gov passes open proposal", "gov_passes", openTarget, 0, 7, 3, vinalize.OutcomeInvalid},
		{"gov passes missing proposal", "gov_passes", missingTarget, 0, 7, 3, vinalize.OutcomeInvalid},
		{"gov denied missing proposal", "gov_denied", missingTarget, 0, 7, 3, vinalize.OutcomeInvalid},
		{"gov passes denied empty winning pool", "gov_passes", denyTarget, 0, 4, 0, vinalize.OutcomeInvalid},
	}

	// Create, Bet, and Settle run inline because the pinned runtime counts
	// helper frames around AssertOriginCall; a helper adds one frame.
	for index, tt := range tests {
		id := CreateMarket(cross(cur), testQuestion, testHeight+1, tt.kind, tt.target, tt.threshold)
		if id != uint64(index+1) {
			t.Fatalf("%s market id %d, want %d", tt.name, id, index+1)
		}
		if tt.yesStake > 0 {
			attachBetStake(tt.yesStake)
			Bet(cross(cur), id, true)
		}
		if tt.noStake > 0 {
			attachBetStake(tt.noStake)
			Bet(cross(cur), id, false)
		}
	}

	testing.SetHeight(testHeight + 1)
	for index, tt := range tests {
		id := uint64(index + 1)
		Settle(cross(cur), id)
		market := mustMarketForTest(id)
		if market.Outcome != tt.wantOutcome {
			t.Fatalf("%s outcome %d, want %d", tt.name, market.Outcome, tt.wantOutcome)
		}
		wantClaimable := tt.yesStake + tt.noStake
		if market.RemainingClaimable != wantClaimable {
			t.Fatalf("%s claimable %d, want %d", tt.name, market.RemainingClaimable, wantClaimable)
		}
		var wantShares int64
		switch tt.wantOutcome {
		case vinalize.OutcomeYes:
			wantShares = tt.yesStake
		case vinalize.OutcomeNo:
			wantShares = tt.noStake
		}
		if market.RemainingWinningShares != wantShares {
			t.Fatalf("%s winning shares %d, want %d", tt.name, market.RemainingWinningShares, wantShares)
		}
	}
}

func TestSettleValsetCountResolver(cur realm, t *testing.T) {
	resetCreationState()
	testing.SetHeight(testHeight)
	testing.SetRealm(testRealm)

	// The harness valset size is whatever the runtime provides, so thresholds
	// are derived from the observed count instead of assuming a fixed set.
	count := int64(len(validators.GetValidators()))
	if count < 0 || count > 1000 {
		t.Fatalf("unexpected valset size %d", count)
	}

	tests := []resolverSettlementCase{}
	if count == 0 {
		tests = append(tests,
			resolverSettlementCase{"valset empty below threshold", "valset_count", "", 1, 7, 3, vinalize.OutcomeNo},
			resolverSettlementCase{"valset empty empty winning pool", "valset_count", "", 1, 4, 0, vinalize.OutcomeInvalid},
		)
	} else {
		tests = append(tests, resolverSettlementCase{"valset at threshold", "valset_count", "", count, 7, 3, vinalize.OutcomeYes})
		if count < 1000 {
			tests = append(tests,
				resolverSettlementCase{"valset below threshold", "valset_count", "", count + 1, 7, 3, vinalize.OutcomeNo},
				resolverSettlementCase{"valset empty winning pool", "valset_count", "", count + 1, 4, 0, vinalize.OutcomeInvalid},
			)
		}
	}

	// Same inline rule as the gov matrix: no helper frames between the test
	// function and CreateMarket, Bet, or Settle.
	for index, tt := range tests {
		id := CreateMarket(cross(cur), testQuestion, testHeight+1, tt.kind, tt.target, tt.threshold)
		if id != uint64(index+1) {
			t.Fatalf("%s market id %d, want %d", tt.name, id, index+1)
		}
		if tt.yesStake > 0 {
			attachBetStake(tt.yesStake)
			Bet(cross(cur), id, true)
		}
		if tt.noStake > 0 {
			attachBetStake(tt.noStake)
			Bet(cross(cur), id, false)
		}
	}

	testing.SetHeight(testHeight + 1)
	for index, tt := range tests {
		id := uint64(index + 1)
		Settle(cross(cur), id)
		market := mustMarketForTest(id)
		if market.Outcome != tt.wantOutcome {
			t.Fatalf("%s outcome %d, want %d", tt.name, market.Outcome, tt.wantOutcome)
		}
		wantClaimable := tt.yesStake + tt.noStake
		if market.RemainingClaimable != wantClaimable {
			t.Fatalf("%s claimable %d, want %d", tt.name, market.RemainingClaimable, wantClaimable)
		}
		var wantShares int64
		switch tt.wantOutcome {
		case vinalize.OutcomeYes:
			wantShares = tt.yesStake
		case vinalize.OutcomeNo:
			wantShares = tt.noStake
		}
		if market.RemainingWinningShares != wantShares {
			t.Fatalf("%s winning shares %d, want %d", tt.name, market.RemainingWinningShares, wantShares)
		}
	}
}
