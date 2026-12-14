package council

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
)

// realmAddr is where the treasury actually sits: the realm's account.
func realmAddr() address {
	return testing.NewCodeRealm("gno.land/r/gnome/council").Address()
}

// act runs fn as an EOA call by who, with ugnot attached. The test
// harness has no bank, so the realm is funded explicitly — otherwise
// every payout would abort on the balance check.
func act(cur realm, who address, ugnot int64, fn func(cur realm)) {
	testing.SetRealm(testing.NewUserRealm(who))
	if ugnot > 0 {
		coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
		testing.SetOriginSend(coins)
		testing.IssueCoins(realmAddr(), coins)
	} else {
		// OriginSend persists across calls in the harness; clear it or a
		// previous send leaks into this one.
		testing.SetOriginSend(nil)
	}
	fn(cross(cur))
}

// fails is act but returns the abort value. Gno aborts raised while
// crossing a realm are not recoverable with recover(); revive() is the
// builtin that catches them.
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
	testing.SetHeight(1000)
}

// --- membership --------------------------------------------------------

func TestJoinStakesAndWeights(cur realm, t *testing.T) {
	reset()

	act(cur, alice, 3_000_000, func(cur realm) { Join(cur) })

	if got := MemberStake(alice); got != 3_000_000 {
		t.Fatalf("stake = %d, want 3000000", got)
	}
	if got := weightOf(alice); got != 3 {
		t.Fatalf("weight = %d, want 3 (1 per GNOT)", got)
	}
	if Treasury() != 3_000_000 {
		t.Fatalf("treasury = %d, want 3000000", Treasury())
	}
}

func TestJoinBelowMinimumAborts(cur realm, t *testing.T) {
	reset()

	v := fails(cur, alice, 100_000, func(cur realm) { Join(cur) })
	if v == nil {
		t.Fatal("expected an abort for a stake under the minimum")
	}
	if MemberCount() != 0 {
		t.Fatalf("members = %d, want 0", MemberCount())
	}
}

func TestWeightIsCapped(cur realm, t *testing.T) {
	reset()

	// 50 GNOT of stake must not buy 50 votes
	act(cur, alice, 50_000_000, func(cur realm) { Join(cur) })
	if got := weightOf(alice); got != MaxWeight {
		t.Fatalf("weight = %d, want the cap %d", got, MaxWeight)
	}
}

func TestLeaveWithdrawsStake(cur realm, t *testing.T) {
	reset()

	act(cur, alice, 2_000_000, func(cur realm) { Join(cur) })
	act(cur, alice, 0, func(cur realm) { Leave(cur) })

	if MemberCount() != 0 {
		t.Fatalf("members = %d, want 0 after leaving", MemberCount())
	}
	if Treasury() != 0 {
		t.Fatalf("treasury = %d, want 0", Treasury())
	}
}

// --- proposals ---------------------------------------------------------

func TestProposeRequiresBond(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	v := fails(cur, alice, 0, func(cur realm) {
		Propose(cur, "Buy a round", "for everyone", bob, 1_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort when proposing without a bond")
	}
	if ProposalCount() != 0 {
		t.Fatalf("proposals = %d, want 0", ProposalCount())
	}
}

func TestProposeRejectsSpendBeyondTreasury(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) }) // treasury 5

	v := fails(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Too big", "", bob, 50_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort for a spend larger than the treasury")
	}
}

func TestProposeRejectsSelfPay(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	v := fails(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Pay myself", "", alice, 1_000_000)
	})
	if v == nil {
		t.Fatal("expected an abort when the recipient is the proposer")
	}
}

func TestVoteIsWeightedAndUnique(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) }) // weight 5
	act(cur, bob, 2_000_000, func(cur realm) { Join(cur) })   // weight 2

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Fund the jukebox", "it is quiet in here", carol, 1_000_000)
	})

	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, false) })

	p, _ := GetProposal(id)
	if p.Yes != 5 {
		t.Fatalf("yes = %d, want 5", p.Yes)
	}
	if p.No != 2 {
		t.Fatalf("no = %d, want 2", p.No)
	}

	v := fails(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })
	if v == nil {
		t.Fatal("expected an abort on a second vote from the same member")
	}
}

func TestNonMemberCannotVote(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Something", "", bob, 1_000_000)
	})

	v := fails(cur, carol, 0, func(cur realm) { Vote(cur, id, true) })
	if v == nil {
		t.Fatal("expected an abort when a non-member votes")
	}
}

func TestFinalizeBeforeDeadlineAborts(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Too early", "", bob, 1_000_000)
	})

	v := fails(cur, alice, 0, func(cur realm) { Finalize(cur, id) })
	if v == nil {
		t.Fatal("expected an abort when finalising inside the voting window")
	}
}

// --- the full treasury flow -------------------------------------------

func TestPassedProposalPaysRecipient(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) }) // treasury 5
	act(cur, bob, 3_000_000, func(cur realm) { Join(cur) })   // treasury 8

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) { // bond 1 -> treasury 9
		id = Propose(cur, "Pay the bard", "three nights of songs", dave, 2_000_000)
	})

	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, true) })

	testing.SkipHeights(VotingBlocks + 1)

	if !FinalizeCalled(cur, id) {
		t.Fatal("proposal should have passed")
	}

	before := Treasury()
	paid := ExecutePaid(cur, id)
	if paid != 2_000_000 {
		t.Fatalf("paid = %d, want 2000000", paid)
	}

	p, _ := GetProposal(id)
	if p.Status != StatusExecuted {
		t.Fatalf("status = %d, want executed", p.Status)
	}
	if p.Amount != 0 || p.Bond != 0 {
		t.Fatalf("amount/bond not zeroed after payout: %d/%d", p.Amount, p.Bond)
	}
	// payout 2 + bond refund 1 leave the treasury lower by 3
	if Treasury() != before-3_000_000 {
		t.Fatalf("treasury = %d, want %d", Treasury(), before-3_000_000)
	}
}

func TestRejectedProposalKeepsBond(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })
	act(cur, bob, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Buy a pet dragon", "expensive", dave, 1_000_000)
	})

	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })
	act(cur, bob, 0, func(cur realm) { Vote(cur, id, false) })

	testing.SkipHeights(VotingBlocks + 1)

	if FinalizeCalled(cur, id) {
		t.Fatal("a 5-5 tie must not pass")
	}

	p, _ := GetProposal(id)
	if p.Status != StatusRejected {
		t.Fatalf("status = %d, want rejected", p.Status)
	}

	v := fails(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	if v == nil {
		t.Fatal("a rejected proposal must not be executable")
	}
}

func TestDoubleExecuteAborts(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "One time only", "", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })
	testing.SkipHeights(VotingBlocks + 1)
	FinalizeCalled(cur, id)
	ExecutePaid(cur, id)

	v := fails(cur, alice, 0, func(cur realm) { Execute(cur, id) })
	if v == nil {
		t.Fatal("expected an abort on a second Execute")
	}
}

func TestCancelRefundsBond(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Never mind", "", bob, 1_000_000)
	})
	before := Treasury()

	act(cur, alice, 0, func(cur realm) { Cancel(cur, id) })

	if Treasury() != before-1_000_000 {
		t.Fatalf("treasury = %d, want %d after the bond refund", Treasury(), before-1_000_000)
	}
	p, _ := GetProposal(id)
	if p.Status != StatusCancelled {
		t.Fatalf("status = %d, want cancelled", p.Status)
	}
}

func TestCancelBlockedAfterVotes(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })

	var id int64
	act(cur, alice, 1_000_000, func(cur realm) {
		id = Propose(cur, "Has votes", "", bob, 1_000_000)
	})
	act(cur, alice, 0, func(cur realm) { Vote(cur, id, true) })

	v := fails(cur, alice, 0, func(cur realm) { Cancel(cur, id) })
	if v == nil {
		t.Fatal("a proposal with votes must not be cancellable")
	}
}

// --- rendering ---------------------------------------------------------

func TestRenderDashboard(cur realm, t *testing.T) {
	reset()

	out := Render("")
	if !strings.Contains(out, "Tavern Council") {
		t.Fatal("dashboard missing title")
	}

	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })
	act(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "Hire a bouncer", "the gnomes are rowdy", bob, 1_000_000)
	})

	out = Render("")
	if !strings.Contains(out, "Hire a bouncer") {
		t.Fatal("dashboard missing the proposal")
	}
	if !strings.Contains(out, "5 GNOT") {
		t.Fatal("dashboard missing the treasury figure")
	}

	one := Render("proposal/1")
	if !strings.Contains(one, "Hire a bouncer") {
		t.Fatal("proposal page missing the title")
	}
}

func TestRenderEscapesTableBreakout(cur realm, t *testing.T) {
	reset()
	act(cur, alice, 5_000_000, func(cur realm) { Join(cur) })
	act(cur, alice, 1_000_000, func(cur realm) {
		Propose(cur, "evil | title | injection", "", bob, 1_000_000)
	})

	out := Render("")
	if strings.Contains(out, "| evil | title | injection |") {
		t.Fatal("title was not escaped: table breakout possible")
	}
}

// --- small wrappers so the assertions above stay readable --------------

func FinalizeCalled(cur realm, id int64) bool {
	var res bool
	testing.SetRealm(testing.NewUserRealm(alice))
	res = Finalize(cross(cur), id)
	return res
}

func ExecutePaid(cur realm, id int64) int64 {
	var res int64
	testing.SetRealm(testing.NewUserRealm(alice))
	res = Execute(cross(cur), id)
	return res
}
