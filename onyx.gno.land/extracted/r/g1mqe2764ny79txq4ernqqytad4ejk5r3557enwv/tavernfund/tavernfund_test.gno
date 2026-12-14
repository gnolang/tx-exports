package tavernfund

// Tests follow the komit idiom: every call that may panic or move coins
// goes through a cross(cur) call, because revive() only catches panics
// that cross a realm boundary. Internal functions take an explicit `now`
// so deadlines can be simulated; thin wrappers below give them a
// `cur realm` first parameter so they can be called via cross(cur).

import (
	"strings"
	"testing"

	"chain"
	"chain/banker"
)

var (
	userA = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	userB = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	userC = address("g1ffzx8y9k2v0m3n4p5q6r7s8t9u0v1w2x3y4z5")
)

func resetState() {
	campaigns = nil
	pledges = nil
	nextCampaignID = 1
}

func assertPanics(t *testing.T, label string, fn func()) {
	t.Helper()
	if r := revive(fn); r == nil {
		t.Fatalf("expected panic for case %q, but succeeded", label)
	}
}

// Cross-call wrappers for the internal (time-parameterised) functions.

func createForTest(cur realm, caller address, title, desc string, goal, deadline, now int64) int {
	return createCampaign(caller, title, desc, goal, deadline, now)
}

func pledgeForTest(cur realm, caller address, sent int64, id int, now int64) {
	pledgeOn(caller, sent, id, now)
}

func releaseForTest(cur realm, caller address, id int, now int64) int64 {
	return releaseOn(cur, caller, id, now)
}

func refundForTest(cur realm, caller address, id int, now int64) int64 {
	return refundOn(cur, caller, id, now)
}

func cancelForTest(cur realm, caller address, id int, now int64) {
	cancelOn(caller, id, now)
}

// pledgeViaPublicPath funds the realm like a real payable call and then
// calls the public Pledge function. realmAddr must be captured from
// cur.Address() before any SetRealm call: SetRealm mutates the test's cur
// in place, so cur.Address() afterwards is the user's address.
func pledgeViaPublicPath(cur realm, realmAddr address, user address, id int, amount int64) {
	coins := chain.NewCoins(chain.NewCoin(DenomUgnot, amount))
	testing.IssueCoins(realmAddr, coins)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(user))
	Pledge(cross(cur), id)
}

func createViaPublicPath(cur realm, user address, title, desc string, goal, deadline int64) int {
	testing.SetRealm(testing.NewUserRealm(user))
	return CreateCampaign(cross(cur), title, desc, goal, deadline)
}

func TestCreatePledgeReleaseHappyPath(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	ro := banker.NewReadonlyBanker()
	now := nowUnix()
	deadline := now + 7*24*3600

	id := createViaPublicPath(cur, userA, "Tavern roof fund", "Fix the leaking roof", 10_000_000, deadline)
	if id != 1 {
		t.Fatalf("expected campaign id 1, got %d", id)
	}
	if NumCampaigns() != 1 || CampaignGoal(1) != 10_000_000 {
		t.Fatalf("unexpected campaign state")
	}

	// Two backers pledge 6 + 5 GNOT = 11 GNOT > 10 GNOT goal.
	pledgeViaPublicPath(cur, realmAddr, userB, 1, 6_000_000)
	pledgeViaPublicPath(cur, realmAddr, userC, 1, 5_000_000)
	if CampaignRaised(1) != 11_000_000 {
		t.Fatalf("expected raised 11000000, got %d", CampaignRaised(1))
	}
	if PledgeOf(1, userB) != 6_000_000 {
		t.Fatalf("expected userB pledge 6000000, got %d", PledgeOf(1, userB))
	}

	// Release before the deadline is rejected (public path, real time).
	assertPanics(t, "release before deadline", func() {
		testing.SetRealm(testing.NewUserRealm(userB))
		Release(cross(cur), 1)
	})

	// After the deadline, release pays the creator the full amount.
	balBefore := ro.GetCoin(userA, DenomUgnot)
	paid := releaseForTest(cross(cur), userB, 1, deadline+1)
	if paid != 11_000_000 {
		t.Fatalf("expected payout 11000000, got %d", paid)
	}
	if got := ro.GetCoin(userA, DenomUgnot) - balBefore; got != 11_000_000 {
		t.Fatalf("expected creator balance +11000000, got %d", got)
	}
	if CampaignStatus(1) != "released" {
		t.Fatalf("expected status released, got %q", CampaignStatus(1))
	}

	// A second release is rejected.
	assertPanics(t, "double release", func() {
		releaseForTest(cross(cur), userB, 1, deadline+1)
	})

	// Refunds are rejected for a funded campaign.
	assertPanics(t, "refund on funded campaign", func() {
		refundForTest(cross(cur), userB, 1, deadline+1)
	})
}

func TestFailedCampaignRefunds(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	ro := banker.NewReadonlyBanker()
	now := nowUnix()
	deadline := now + 24*3600

	createViaPublicPath(cur, userA, "New ale recipe", "Brew a winter ale", 20_000_000, deadline)
	pledgeViaPublicPath(cur, realmAddr, userB, 1, 6_000_000)
	pledgeViaPublicPath(cur, realmAddr, userC, 1, 5_000_000)

	// Refund before the deadline is rejected (public path, real time).
	assertPanics(t, "refund before deadline", func() {
		testing.SetRealm(testing.NewUserRealm(userB))
		ClaimRefund(cross(cur), 1)
	})

	// After the deadline, each backer gets their own pledges back.
	balBefore := ro.GetCoin(userB, DenomUgnot)
	refunded := refundForTest(cross(cur), userB, 1, deadline+1)
	if refunded != 6_000_000 {
		t.Fatalf("expected refund 6000000, got %d", refunded)
	}
	if got := ro.GetCoin(userB, DenomUgnot) - balBefore; got != 6_000_000 {
		t.Fatalf("expected userB balance +6000000, got %d", got)
	}
	if PledgeOf(1, userB) != 0 {
		t.Fatalf("expected userB unrefunded 0, got %d", PledgeOf(1, userB))
	}

	// A second refund for the same backer is rejected.
	assertPanics(t, "double refund", func() {
		refundForTest(cross(cur), userB, 1, deadline+1)
	})

	// The other backer can still claim theirs.
	if refunded := refundForTest(cross(cur), userC, 1, deadline+1); refunded != 5_000_000 {
		t.Fatalf("expected userC refund 5000000, got %d", refunded)
	}

	// Release is rejected for a failed campaign.
	assertPanics(t, "release on failed campaign", func() {
		releaseForTest(cross(cur), userB, 1, deadline+1)
	})
}

func TestInvalidCreatesRejected(cur realm, t *testing.T) {
	resetState()
	now := nowUnix()
	deadline := now + 24*3600

	assertPanics(t, "empty title", func() {
		createForTest(cross(cur), userA, "   ", "desc", 10_000_000, deadline, now)
	})
	assertPanics(t, "goal below minimum", func() {
		createForTest(cross(cur), userA, "T", "desc", 999_999, deadline, now)
	})
	assertPanics(t, "goal above maximum", func() {
		createForTest(cross(cur), userA, "T", "desc", 1_000_000_000_001, deadline, now)
	})
	assertPanics(t, "deadline too soon", func() {
		createForTest(cross(cur), userA, "T", "desc", 10_000_000, now+60, now)
	})
	assertPanics(t, "deadline too far", func() {
		createForTest(cross(cur), userA, "T", "desc", 10_000_000, now+91*24*3600, now)
	})
	if NumCampaigns() != 0 {
		t.Fatalf("no campaign should have been recorded")
	}
}

func TestInvalidPledgesRejected(cur realm, t *testing.T) {
	resetState()
	now := nowUnix()
	deadline := now + 24*3600
	createForTest(cross(cur), userA, "T", "desc", 10_000_000, deadline, now)

	assertPanics(t, "pledge to unknown campaign", func() {
		pledgeForTest(cross(cur), userB, 1_000_000, 99, now)
	})
	assertPanics(t, "pledge below minimum", func() {
		pledgeForTest(cross(cur), userB, 999, 1, now)
	})
	assertPanics(t, "pledge after deadline", func() {
		pledgeForTest(cross(cur), userB, 1_000_000, 1, deadline)
	})
	if CampaignRaised(1) != 0 {
		t.Fatalf("no pledge should have been recorded")
	}
}

func TestCancelRules(cur realm, t *testing.T) {
	resetState()
	now := nowUnix()
	deadline := now + 24*3600
	createForTest(cross(cur), userA, "T", "desc", 10_000_000, deadline, now)

	// Only the creator can cancel.
	assertPanics(t, "cancel by non-creator", func() {
		cancelForTest(cross(cur), userB, 1, now)
	})

	// Creator cancels a campaign with no pledges.
	cancelForTest(cross(cur), userA, 1, now)
	if CampaignStatus(1) != "cancelled" {
		t.Fatalf("expected status cancelled, got %q", CampaignStatus(1))
	}

	// Pledges to a cancelled campaign are rejected.
	assertPanics(t, "pledge to cancelled campaign", func() {
		pledgeForTest(cross(cur), userB, 1_000_000, 1, now)
	})

	// A campaign with pledges cannot be cancelled.
	createForTest(cross(cur), userA, "T2", "desc", 10_000_000, deadline, now)
	pledgeForTest(cross(cur), userB, 1_000_000, 2, now)
	assertPanics(t, "cancel with pledges", func() {
		cancelForTest(cross(cur), userA, 2, now)
	})
}

func TestRenderContainsKeyContent(cur realm, t *testing.T) {
	resetState()
	now := nowUnix()
	createCampaign(userA, "Tavern roof fund", "Fix the leaking roof", 10_000_000, now+7*24*3600, now)
	pledgeOn(userB, 6_000_000, 1, now)

	home := Render("")
	for _, want := range []string{"TavernFund", "Campaigns", "Tavern roof fund", "CreateCampaign", "Pledge", "Release", "ClaimRefund"} {
		if !strings.Contains(home, want) {
			t.Fatalf("home render missing %q", want)
		}
	}

	detail := Render("/1")
	for _, want := range []string{"Tavern roof fund", "Fix the leaking roof", "10 GNOT", "6 GNOT", "60%"} {
		if !strings.Contains(detail, want) {
			t.Fatalf("detail render missing %q", want)
		}
	}
}
