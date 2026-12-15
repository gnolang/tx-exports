package hall2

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
	return testing.NewCodeRealm("gno.land/r/gnome/hall2").Address()
}

// act runs fn as an EOA call by who, attaching ugnot. The harness has no
// bank, so the realm is funded explicitly; OriginSend must be cleared on
// every call or a previous send leaks into the next one.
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

// fails is act but returns the abort value. Aborts raised while crossing
// a realm are not recoverable with recover(); revive() catches them.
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
	proposals = nil
	nextID = 1
	members = nil
	treasury = 0
	donated = 0
	bonded = 0
	paused = false
	guardian = noAddr
	testing.SetHeight(1000)
}

// seat puts a member on the council with the given stake.
func seat(cur realm, who address, gnots int64) {
	act(cur, who, gnots*1_000_000, func(cur realm) { Join(cur) })
}

// --- seats and weight --------------------------------------------------

func TestJoinEarnsOneVotePerGnot(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 3)

	if MemberStake(alice) != 3_000_000 {
		t.Fatalf("stake = %d, want 3000000", MemberStake(alice))
	}
	if MemberWeight(alice) != 3 {
		t.Fatalf("weight = %d, want 3", MemberWeight(alice))
	}
	if Treasury() != 3_000_000 {
		t.Fatalf("treasury = %d, want 3000000", Treasury())
	}
	// stake is held, not donated
	if DonatedTotal() != 0 {
		t.Fatalf("donated = %d, want 0", DonatedTotal())
	}
	if StakedTotal() != 3_000_000 {
		t.Fatalf("staked = %d, want 3000000", StakedTotal())
	}
}

func TestWeightCappedSoWhalesCannotBuyTheRoom(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 50)

	if got := MemberWeight(alice); got != MaxWeight {
		t.Fatalf("weight = %d, want the cap %d", got, MaxWeight)
	}
}

func TestJoinBelowMinimumAborts(cur realm, t *testing.T) {
	reset()
	v := fails(cur, alice, 100_000, func(cur realm) { Join(cur) })
	if v == nil {
		t.Fatal("expected an abort for a stake under the minimum")
	}
}

func TestDonateFillsStrongboxWithoutSeat(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 7_000_000, func(cur realm) { Donate(cur) })

	if Treasury() != 7_000_000 {
		t.Fatalf("treasury = %d, want 7000000", Treasury())
	}
	if MemberCount() != 0 {
		t.Fatalf("members = %d, want 0", MemberCount())
	}
	if DonatedTotal() != 7_000_000 {
		t.Fatalf("donated = %d, want 7000000", DonatedTotal())
	}
}

func TestLeaveReleasesDelegationsPointingAtYou(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 1)
	act(cur, bob, 0, func(cur realm) { DelegateTo(cur, alice) })

	if DelegateOf(bob) != alice {
		t.Fatal("bob should be delegating to alice")
	}

	act(cur, alice, 0, func(cur realm) { Leave(cur) })

	if DelegateOf(bob) != noAddr {
		t.Fatal("bob's delegation must be released when alice leaves")
	}
	if EffectiveWeight(bob) != 1 {
		t.Fatalf("bob effective weight = %d, want 1 after the release", EffectiveWeight(bob))
	}
}

// --- liquid delegation -------------------------------------------------

func TestDelegationMovesWeight(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 3)
	seat(cur, carol, 4)

	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })

	if DelegateOf(alice) != bob {
		t.Fatal("alice should be delegating to bob")
	}
	if EffectiveWeight(bob) != 5 {
		t.Fatalf("bob effective = %d, want 5 (own 3 + alice 2)", EffectiveWeight(bob))
	}
	if EffectiveWeight(alice) != 0 {
		t.Fatalf("alice effective = %d, want 0 while delegating", EffectiveWeight(alice))
	}
	// carol untouched
	if EffectiveWeight(carol) != 4 {
		t.Fatalf("carol effective = %d, want 4", EffectiveWeight(carol))
	}
}

func TestDelegationIsTransitive(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 1)
	seat(cur, bob, 1)
	seat(cur, carol, 1)

	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })
	act(cur, bob, 0, func(cur realm) { DelegateTo(cur, carol) })

	// alice -> bob -> carol, so carol commands all three votes
	if got := EffectiveWeight(carol); got != 3 {
		t.Fatalf("carol effective = %d, want 3", got)
	}
	if got := EffectiveWeight(bob); got != 0 {
		t.Fatalf("bob effective = %d, want 0", got)
	}
}

func TestDelegationCycleIsRefused(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 1)
	seat(cur, bob, 1)

	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })

	v := fails(cur, bob, 0, func(cur realm) { DelegateTo(cur, alice) })
	if v == nil {
		t.Fatal("expected an abort: bob delegating to alice would close a cycle")
	}
	if DelegateOf(bob) != noAddr {
		t.Fatal("bob's delegation must be unchanged after the refusal")
	}
}

func TestCannotDelegateToNonMember(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 1)

	v := fails(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })
	if v == nil {
		t.Fatal("expected an abort when delegating to someone without a seat")
	}
}

func TestDelegatorCannotAlsoVote(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 1)
	// hall2 refuses to spend staked money, so the pot needs free funds
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "One round", "", carol, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })

	v := fails(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "I want it") })
	if v == nil {
		t.Fatal("a delegating member must not vote in person")
	}
}

func TestDelegateVotesWholeBloc(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 3)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Big spend", "", carol, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "the bloc agrees") })

	p, _ := GetProposal(id)
	if p.Yes != 5 {
		t.Fatalf("yes = %d, want 5 (both seats)", p.Yes)
	}
	if p.Voters != 1 {
		t.Fatalf("voters = %d, want 1 ballot", p.Voters)
	}
}

func TestEarlyFinalizeWhenEverySeatVoted(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 2)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Close early", "", carol, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "yes too") })

	// still inside the window, but nobody is left to vote
	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if !passed {
		t.Fatal("finalize should succeed once every seat has voted")
	}
}

func TestEarlyFinalizeBlockedWhileSeatsPending(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 2)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Only one voted", "", carol, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })

	v := fails(cur, dave, 0, func(cur realm) { Finalize(cur, id) })
	if v == nil {
		t.Fatal("expected an abort: bob has not voted yet")
	}
}

// --- ballots -----------------------------------------------------------

func TestVoteStoresReasonAndHeight(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })
	testing.SetHeight(4242)

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Jukebox", "", dave, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "the tavern is too quiet") })

	p, _ := GetProposal(id)
	if len(p.Votes) != 1 {
		t.Fatalf("ballots = %d, want 1", len(p.Votes))
	}
	if p.Votes[0].Reason != "the tavern is too quiet" {
		t.Fatalf("reason = %q", p.Votes[0].Reason)
	}
	if p.Votes[0].AtHeight != 4242 {
		t.Fatalf("height = %d, want 4242", p.Votes[0].AtHeight)
	}
	if MemberVotes(alice) != 1 {
		t.Fatalf("soulbound vote count = %d, want 1", MemberVotes(alice))
	}
}

func TestDoubleVoteAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Once", "", dave, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })

	v := fails(cur, alice, 0, func(cur realm) { Vote(cur, id, false, "no") })
	if v == nil {
		t.Fatal("expected an abort on a second vote")
	}
}

func TestVoteClosedAfterDeadline(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Expired", "", dave, 1_000_000)
	})
	testing.SkipHeights(VotingBlocks + 1)

	v := fails(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "late") })
	if v == nil {
		t.Fatal("expected an abort for voting past the deadline")
	}
}

// --- the money path ----------------------------------------------------

func TestPassedProposalPaysRecipientAndRefundsBond(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	seat(cur, bob, 5)
	act(cur, alice, 4_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Pay the bard", "three nights of songs", dave, 2_000_000)
	})
	if BondedTotal() != 1_000_000 {
		t.Fatalf("bonded = %d, want 1000000", BondedTotal())
	}

	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "worth it") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true, "agreed") })
	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if !passed {
		t.Fatal("proposal should have passed")
	}

	// hall2 holds every passed payout for ExecDelay blocks first
	settled, _ := GetProposal(id)
	testing.SetHeight(settled.Eta + 1)

	before := Treasury()
	var paid int64
	act(cur, dave, 0, func(cur realm) { paid = Execute(cur, id) })

	if paid != 2_000_000 {
		t.Fatalf("paid = %d, want 2000000", paid)
	}
	p, _ := GetProposal(id)
	if p.Status != StatusExecuted {
		t.Fatalf("status = %d, want executed", p.Status)
	}
	if p.Amount != 0 || p.Bond != 0 {
		t.Fatalf("amount/bond not zeroed: %d/%d", p.Amount, p.Bond)
	}
	// payout 2 plus the bond refund 1 leave the strongbox 3 lighter
	if Treasury() != before-3_000_000 {
		t.Fatalf("treasury = %d, want %d", Treasury(), before-3_000_000)
	}
	if BondedTotal() != 0 {
		t.Fatalf("bonded = %d, want 0 after settlement", BondedTotal())
	}
}

func TestRejectedProposalKeepsBondAndCannotExecute(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 4)
	seat(cur, bob, 4)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Pet dragon", "expensive", dave, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "dragons are cool") })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, false, "they eat the furniture") })
	testing.SkipHeights(VotingBlocks + 1)

	var passed bool
	act(cur, dave, 0, func(cur realm) { passed = Finalize(cur, id) })
	if passed {
		t.Fatal("a 4-4 tie must not pass")
	}

	p, _ := GetProposal(id)
	if p.Status != StatusRejected {
		t.Fatalf("status = %d, want rejected", p.Status)
	}
	// the bond is slashed: it is no longer refundable
	if BondedTotal() != 0 {
		t.Fatalf("bonded = %d, want 0 after the slash", BondedTotal())
	}
	v := fails(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	if v == nil {
		t.Fatal("a rejected proposal must not be executable")
	}
}

func TestDoubleExecuteAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Pay once", "", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "sure") })
	testing.SkipHeights(VotingBlocks + 1)
	act(cur, dave, 0, func(cur realm) { Finalize(cur, id) })
	delay, _ := GetProposal(id)
	testing.SetHeight(delay.Eta + 1)
	act(cur, dave, 0, func(cur realm) { Execute(cur, id) })

	v := fails(cur, dave, 0, func(cur realm) { Execute(cur, id) })
	if v == nil {
		t.Fatal("expected an abort on a second Execute")
	}
}

func TestProposeBeyondTreasuryAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)

	v := fails(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Too big", "", bob, 50_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort for a spend larger than the strongbox")
	}
}

func TestProposeWithoutBondAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)

	v := fails(cur, alice, 0, func(cur realm) {
		Propose(cur, "Free idea", "", bob, 1_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort when proposing without a bond")
	}
	if ProposalCount() != 0 {
		t.Fatalf("proposals = %d, want 0", ProposalCount())
	}
}

func TestSelfPayAborts(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)

	v := fails(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Pay me", "", alice, 1_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort when the proposer is the recipient")
	}
}

func TestCancelRefundsBond(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Never mind", "", bob, 1_000_000)
	})
	before := Treasury()
	act(cur, alice, 0, func(cur realm) { Cancel(cur, id) })

	if Treasury() != before-1_000_000 {
		t.Fatalf("treasury = %d, want %d", Treasury(), before-1_000_000)
	}
	p, _ := GetProposal(id)
	if p.Status != StatusCancelled {
		t.Fatalf("status = %d, want cancelled", p.Status)
	}
}

func TestCancelBlockedAfterVote(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Has votes", "", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "yes") })

	v := fails(cur, alice, 0, func(cur realm) { Cancel(cur, id) })
	if v == nil {
		t.Fatal("a proposal with ballots must not be cancellable")
	}
}

// --- rendering ---------------------------------------------------------

func TestRenderDashboardShowsStrongboxAndBoard(cur realm, t *testing.T) {
	reset()

	out := Render("")
	if !strings.Contains(out, "Tavern Hall") {
		t.Fatal("dashboard missing the title")
	}
	if !strings.Contains(out, "The strongbox") {
		t.Fatal("dashboard missing the treasury panel")
	}

	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })
	act(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Hire a bouncer", "the gnomes are rowdy", bob, 1_000_000)
	})

	out = Render("")
	if !strings.Contains(out, "Hire a bouncer") {
		t.Fatal("dashboard missing the proposal")
	}
	if !strings.Contains(out, "8 GNOT") {
		t.Fatalf("dashboard missing the treasury figure: %s", out)
	}
	if !strings.Contains(out, "▱") {
		t.Fatalf("dashboard missing the tally bar: %s", out)
	}

	// once a ballot lands the bar fills in
	act(cur, alice, 0, func(cur realm) { Vote(cur, 1, true, "hire them") })
	out = Render("")
	if !strings.Contains(out, "▰") {
		t.Fatalf("tally bar did not fill after a vote: %s", out)
	}
}

func TestRenderProposalShowsReason(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Buy candles", "it is dark in here", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true, "cannot read the menu") })

	out := Render("proposal/" + itoa(id))
	if !strings.Contains(out, "Buy candles") {
		t.Fatal("proposal page missing the title")
	}
	if !strings.Contains(out, "cannot read the menu") {
		t.Fatal("proposal page missing the ballot reason")
	}
	if !strings.Contains(out, "What happens next") {
		t.Fatal("proposal page missing the next-step panel")
	}
}

func TestRenderMembersShowsDelegation(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 2)
	seat(cur, bob, 3)
	act(cur, alice, 0, func(cur realm) { DelegateTo(cur, bob) })

	out := Render("members")
	if !strings.Contains(out, "seating chart") {
		t.Fatal("members page missing the title")
	}
	if !strings.Contains(out, "Most influential seat") {
		t.Fatal("members page missing the influence line")
	}
	// bob commands 5 votes: his own 3 plus alice's 2
	if !strings.Contains(out, "commanding 5 vote(s)") {
		t.Fatalf("members page wrong influence line:\n%s", out)
	}
}

func TestRenderEscapesInjections(cur realm, t *testing.T) {
	reset()
	seat(cur, alice, 5)
	act(cur, alice, 2_000_000, func(cur realm) { Donate(cur) })
	act(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "evil | title | injection", "line one\n# heading\n| a | b |", bob, 1_000_000)
	})

	out := Render("")
	if strings.Contains(out, "| evil | title | injection |") {
		t.Fatal("title was not escaped: table breakout possible")
	}
	one := Render("proposal/1")
	if strings.Contains(one, "\n# heading") {
		t.Fatal("detail was not escaped: heading injection possible")
	}
}

func TestUnknownPathsAreSafe(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render("nonsense"), "Unknown page") {
		t.Fatal("unknown path should say so")
	}
	if !strings.Contains(Render("proposal/abc"), "No such proposal") {
		t.Fatal("non-numeric id should be rejected")
	}
	if !strings.Contains(Render("proposal/999"), "No such proposal") {
		t.Fatal("missing proposal should be reported")
	}
}
