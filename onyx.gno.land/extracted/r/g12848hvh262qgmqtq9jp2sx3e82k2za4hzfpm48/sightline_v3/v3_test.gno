package sightline_v3

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
)

func TestWeightedVotingByAnalystTier(cur realm, t *testing.T) {
	resetState()

	senior := testutils.TestAddress("v3_senior")
	scout := testutils.TestAddress("v3_scout")
	t1 := testutils.TestAddress("v3_target1")
	t2 := testutils.TestAddress("v3_target2")
	t3 := testutils.TestAddress("v3_target3")
	suspect := testutils.TestAddress("v3_suspect")

	if VoteWeight(scout) != 1 {
		t.Fatalf("expected Scout vote weight 1, got %d", VoteWeight(scout))
	}

	// Senior registers 3 labels -> 30 points -> Senior Analyst -> 3x vote power.
	testing.SetOriginCaller(senior)
	RegisterLabel(cross(cur), t1, "Validator A", "Validator", "Verified")
	RegisterLabel(cross(cur), t2, "Validator B", "Validator", "Verified")
	RegisterLabel(cross(cur), t3, "Validator C", "Validator", "Verified")
	RegisterLabel(cross(cur), suspect, "Unknown Contract", "Other", "Under review")

	if VoteWeight(senior) != 3 {
		t.Fatalf("expected Senior Analyst vote weight 3, got %d", VoteWeight(senior))
	}

	// Scout (1x) endorses t1 -> trust +1 (Neutral)
	testing.SetOriginCaller(scout)
	Endorse(cross(cur), t1)
	if TrustScore(t1) != 1 {
		t.Fatalf("expected trust score 1 after Scout endorse, got %d", TrustScore(t1))
	}

	// Senior (3x) endorses t1 -> trust becomes 1 + 3 = 4 (Verified)
	testing.SetOriginCaller(senior)
	Endorse(cross(cur), t1)
	if TrustScore(t1) != 4 || TrustStatus(t1) != "Verified" {
		t.Fatalf("expected Verified score 4, got %s (%d)", TrustStatus(t1), TrustScore(t1))
	}

	// Senior (3x) flags suspect -> weightedFlags = 3, score = -6 -> High Risk immediately
	Flag(cross(cur), suspect)
	if TrustScore(suspect) != -6 || !IsRisky(suspect) {
		t.Fatalf("expected High Risk with score -6, got score=%d risky=%v", TrustScore(suspect), IsRisky(suspect))
	}

	if !strings.Contains(GetLabelJSON(t1.String()), `"weightedEndorsements":4`) {
		t.Fatalf("expected weightedEndorsements in label JSON: %s", GetLabelJSON(t1.String()))
	}
	if !strings.Contains(ListAnalystsJSON(10), `"voteWeight":3`) {
		t.Fatalf("expected voteWeight in analyst JSON: %s", ListAnalystsJSON(10))
	}
}

func TestBountyDeadlineExpiryAndRefund(cur realm, t *testing.T) {
	resetState()

	creator := testutils.TestAddress("v3_creator")
	hunter := testutils.TestAddress("v3_hunter")
	lateHunter := testutils.TestAddress("v3_late")
	target := testutils.TestAddress("v3_bounty_target")
	realmAddr := testing.NewCodeRealm("gno.land/r/g12848hvh262qgmqtq9jp2sx3e82k2za4hzfpm48/sightline_v3").Address()

	reward := int64(500000)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", reward)))
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", reward)))
	id := PostBounty(cross(cur), target, "Investigate funding source", 10)
	testing.SetOriginSend(nil)

	if !strings.Contains(ListBountiesJSON("Open", 10), `"deadlineBlock":`) {
		t.Fatalf("expected deadlineBlock in bounty JSON")
	}

	// Hunter submits before deadline
	testing.SetOriginCaller(hunter)
	SubmitBountyIntel(cross(cur), id, "Spam Guess", "Other", "Low quality guess")

	// Creator cannot cancel before deadline while submissions exist
	testing.SetOriginCaller(creator)
	assertPanics(t, "cancel before deadline with submissions", func() {
		CancelBounty(cross(cur), id)
	})

	// Advance chain height past deadline
	testing.SkipHeights(15)

	// Late submissions are rejected after deadline
	testing.SetOriginCaller(lateHunter)
	assertPanics(t, "submit after deadline", func() {
		SubmitBountyIntel(cross(cur), id, "Late Report", "Builder", "Too late")
	})

	// Creator can now cancel and reclaim escrowed ugnot even with spam submissions
	testing.SetOriginCaller(creator)
	CancelBounty(cross(cur), id)

	bnk := banker.NewReadonlyBanker()
	if bal := bnk.GetCoins(creator).AmountOf("ugnot"); bal != reward {
		t.Fatalf("expected creator refund %d ugnot, got %d", reward, bal)
	}
}