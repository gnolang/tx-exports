package civic

import (
	"strings"
	"testing"

	"chain"
)

var (
	alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
	bob   = address("g125t352u4pmdrr57emc4pe04y40sknr5ztng5mt")
	carol = address("g126gx6p6d3da4ymef35ury6874j6kys044r7zlg")
	dave  = address("g12m7ryva2vsw3twqdtuc9awufwzwtk5al4v4ksd")
	erin  = address("g13awn2575t8s2vf3svlprc4dg0e9z5wchejdxk8")
)

func realmAddr() address {
	return testing.NewCodeRealm("gno.land/r/gnome/civic").Address()
}

func act(cur realm, who address, ugnot int64, fn func(cur realm)) {
	testing.SetRealm(testing.NewUserRealm(who))
	if ugnot > 0 {
		coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr(), coins)
	} else {
		testing.SetOriginSend(nil)
	}
	fn(cross(cur))
}

func fails(cur realm, who address, ugnot int64, fn func(cur realm)) any {
	testing.SetRealm(testing.NewUserRealm(who))
	if ugnot > 0 {
		coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr(), coins)
	} else {
		testing.SetOriginSend(nil)
	}
	return revive(func() { fn(cross(cur)) })
}

func reset() {
	members = nil
	proposals = nil
	nextID = 1
	treasury = 0
	donated = 0
	lawBook = nil
	enactedLaws = 0
	amendments = 0
	testing.SetHeight(1000)
}

func seat(cur realm, who address, tier int, gnots int64) {
	act(cur, who, gnots*1_000_000, func(cur realm) { Join(cur, tier) })
}

// --- the core claim: power comes from tier, not money -------------------

func TestTierFixesPowerNotStake(cur realm, t *testing.T) {
	reset()
	// a steward pays 1 GNOT, a citizen pays nothing
	seat(cur, alice, TierSteward, 1)
	seat(cur, bob, TierCitizen, 0)

	if MemberPower(alice) != PowerSteward {
		t.Fatalf("steward power = %d, want %d", MemberPower(alice), PowerSteward)
	}
	if MemberPower(bob) != PowerCitizen {
		t.Fatalf("citizen power = %d, want %d", MemberPower(bob), PowerCitizen)
	}
}

func TestOverpayingCannotBuyExtraWeight(cur realm, t *testing.T) {
	reset()
	// alice tries to become a founder by sending 50 GNOT but seating as citizen
	seat(cur, alice, TierCitizen, 50)

	if MemberTier(alice) != TierCitizen {
		t.Fatalf("tier = %d, want citizen regardless of the 50 GNOT sent", MemberTier(alice))
	}
	if MemberPower(alice) != PowerCitizen {
		t.Fatalf("power = %d, want %d — stake must not become weight",
			MemberPower(alice), PowerCitizen)
	}
}

func TestFounderCarriesNineNotFiveTimesACitizen(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierFounder, 5)
	seat(cur, bob, TierCitizen, 0)

	if MemberPower(alice) != 9 {
		t.Fatalf("founder power = %d, want 9", MemberPower(alice))
	}
	if MemberPower(alice) == MemberStake(alice)/1_000_000 {
		t.Fatal("power must not equal the GNOT staked")
	}
}

func TestJoinTierWithoutEnoughStakeAborts(cur realm, t *testing.T) {
	reset()
	v := fails(cur, alice, 500_000, func(cur realm) { Join(cur, TierSteward) })
	if v == nil {
		t.Fatal("expected an abort: steward needs 1 GNOT")
	}
}

func TestUnknownTierAborts(cur realm, t *testing.T) {
	reset()
	v := fails(cur, alice, 9_000_000, func(cur realm) { Join(cur, 99) })
	if v == nil {
		t.Fatal("expected an abort for an unknown tier")
	}
}

func TestOneAddressOneSeat(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierCitizen, 0)

	// trying to buy a second, heavier seat must be refused outright
	v := fails(cur, alice, 5_000_000, func(cur realm) { Join(cur, TierFounder) })
	if v == nil {
		t.Fatal("expected an abort: one address holds one seat")
	}
	if MemberCount() != 1 {
		t.Fatalf("members = %d, want 1", MemberCount())
	}
	if MemberTier(alice) != TierCitizen {
		t.Fatal("the existing seat's tier must be unchanged")
	}
}

// --- laws --------------------------------------------------------------

func TestLawPassesOnSimpleMajority(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1) // 3
	seat(cur, bob, TierCitizen, 0)   // 1

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeLaw(cur, "Quiet hours after midnight", "No lute playing past the second bell.")
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "the neighbours complained") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, false, "I liked the lute") })

	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if !passed {
		t.Fatal("3 yes vs 1 no should carry a simple-majority law")
	}
}

func TestLawFailsOnTurnoutFloor(cur realm, t *testing.T) {
	reset()
	// 9 power of founders never votes; one citizen votes alone
	seat(cur, alice, TierFounder, 5)
	seat(cur, bob, TierCitizen, 0)

	var id int64
	act(cur, bob, 0, func(cur realm) {
		id = ProposeLaw(cur, "Free ale on Tuesdays", "The house pays.")
	})
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "obviously") })

	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if passed {
		t.Fatal("1 of 10 power is 10% turnout, under the floor, so it must fail")
	}
}

func TestNonMemberCannotProposeOrVote(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)

	v := fails(cur, erin, 0, func(cur realm) {
		ProposeLaw(cur, "Outsider law", "should not be allowed")
	})
	if v == nil {
		t.Fatal("expected an abort when a non-member proposes")
	}

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeLaw(cur, "Inside law", "fine")
	})
	v = fails(cur, erin, 0, func(cur realm) { Vote(cur, id, true, "let me in") })
	if v == nil {
		t.Fatal("expected an abort when a non-member votes")
	}
}

// --- the constitution binds the law ------------------------------------

func TestUnconstitutionalLawIsRefusedAtProposalTime(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)

	v := fails(cur, alice, 0, func(cur realm) {
		ProposeLaw(cur, "Repeal tiered power",
			"From now on weight = stake so the richest seat decides everything.")
	})
	if v == nil {
		t.Fatal("a law asserting weight = stake must be refused before the vote")
	}
	if ProposalCount() != 0 {
		t.Fatalf("proposals = %d, want 0 — it should never reach the ballot", ProposalCount())
	}
}

func TestOneVotePerGnotIsAlsoUnconstitutional(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)

	v := fails(cur, alice, 0, func(cur realm) {
		ProposeLaw(cur, "Reform", "We move to one vote per GNOT held.")
	})
	if v == nil {
		t.Fatal("one-vote-per-GNOT must be refused as unconstitutional")
	}
}

func TestAmendmentNeedsSupermajority(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierFounder, 5) // 9
	seat(cur, bob, TierSteward, 1)   // 3

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeAmendment(cur, ArtTierPower, "Founders get 12 votes", "Rebalance the chamber.")
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "I would like that") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, false, "no thank you") })

	testing.SkipHeights(VotingBlocks + 1)

	// 9 of 12 cast is 75% yes, which clears 66.6%, and a founder voted yes
	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if !passed {
		t.Fatal("9 yes of 12 cast is above two thirds with a founder in favour, so it should pass")
	}
}

func TestAmendmentBlockedWithoutFounder(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1) // 3
	seat(cur, bob, TierSteward, 1)   // 3

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeAmendment(cur, ArtTierPower, "Stewards get 6 votes", "More weight for stewards.")
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "yes") })

	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if passed {
		t.Fatal("100% yes but no founder in favour must not amend the constitution")
	}
}

func TestAmendmentNeedsNamedArticle(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierFounder, 5)

	v := fails(cur, alice, 0, func(cur realm) {
		ProposeAmendment(cur, "A99", "Vague reform", "no such article")
	})
	if v == nil {
		t.Fatal("expected an abort for an unknown article")
	}
}

// --- treasury ----------------------------------------------------------

func TestSpendLawPaysOnEnact(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)
	seat(cur, bob, TierSteward, 1)
	act(cur, dave, 5_000_000, func(cur realm) { Donate(cur) }) // treasury 5

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeSpend(cur, "Buy candles", "The hall is dark.", erin, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if !passed {
		t.Fatal("the spend law should have passed")
	}

	before := Treasury()
	var paid int64
	act(cur, dave, 0, func(cur realm) { paid = Enact(cur, id) })
	if paid != 1_000_000 {
		t.Fatalf("paid = %d, want 1000000", paid)
	}
	if Treasury() != before-1_000_000 {
		t.Fatalf("treasury = %d, want %d", Treasury(), before-1_000_000)
	}
	if LawCount() != 1 {
		t.Fatalf("laws = %d, want 1", LawCount())
	}
}

func TestSpendBeyondTreasuryAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1) // treasury 1

	v := fails(cur, alice, 0, func(cur realm) {
		ProposeSpend(cur, "Too big", "", erin, 50_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort for a spend beyond the treasury")
	}
}

func TestSelfPayAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierFounder, 5)

	v := fails(cur, alice, 0, func(cur realm) {
		ProposeSpend(cur, "Pay me", "", alice, 1_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort when the proposer is the recipient")
	}
}

func TestEnactRequiresPassed(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeLaw(cur, "Still open", "not voted yet")
	})

	v := fails(cur, alice, 0, func(cur realm) { Enact(cur, id) })
	if v == nil {
		t.Fatal("an open proposal must not be enactable")
	}
}

// --- rendering ---------------------------------------------------------

func TestRenderDashboardShowsTiersAndConstitution(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierFounder, 5)
	seat(cur, bob, TierCitizen, 0)

	out := Render("")
	for _, want := range []string{"Civic Hall", "The tiers", "Constitution", ArtTierPower} {
		if !strings.Contains(out, want) {
			t.Fatalf("dashboard missing %q", want)
		}
	}
}

func TestRenderConstitutionPage(cur realm, t *testing.T) {
	reset()
	out := Render("constitution")
	for _, want := range []string{ArtTierPower, ArtNoSpendNoLaw, ArtOneSeat, "66.6%"} {
		if !strings.Contains(out, want) {
			t.Fatalf("constitution page missing %q", want)
		}
	}
}

func TestRenderRegistryListsSeatsAndLaws(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)
	seat(cur, bob, TierSteward, 1)
	act(cur, dave, 3_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 0, func(cur realm) {
		id = ProposeSpend(cur, "Fix the roof", "It leaks.", erin, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	testing.SkipHeights(VotingBlocks + 1)
	act(cur, dave, 0, func(cur realm) { Finalize(cur, id) })
	act(cur, dave, 0, func(cur realm) { Enact(cur, id) })

	out := Render("registry")
	if !strings.Contains(out, "Public Registry") {
		t.Fatal("registry page missing title")
	}
	if !strings.Contains(out, "Fix the roof") {
		t.Fatal("registry missing the enacted law")
	}
}

func TestRenderEscapesInjection(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, TierSteward, 1)
	act(cur, alice, 0, func(cur realm) {
		ProposeLaw(cur, "evil | title | injection", "line one\n# heading")
	})

	out := Render("")
	if strings.Contains(out, "| evil | title | injection |") {
		t.Fatal("title was not escaped")
	}
	one := Render("proposal/1")
	if strings.Contains(one, "\n# heading") {
		t.Fatal("body was not escaped")
	}
}

func TestUnknownPathsSafe(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render("nope"), "Unknown page") {
		t.Fatal("unknown path should say so")
	}
	if !strings.Contains(Render("proposal/999"), "No such proposal") {
		t.Fatal("missing proposal should be reported")
	}
}
