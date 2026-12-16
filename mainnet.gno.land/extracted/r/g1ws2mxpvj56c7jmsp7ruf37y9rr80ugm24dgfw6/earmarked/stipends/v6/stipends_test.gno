// Tests for the stipends lane: recurring schedules, quorum approval, permissionless
// PayDue, treasury caps, earmark isolation, freeze, stop, pruning, and conservation.
package stipends

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

func TestStipendsLifecycleAndApprovals(cur realm, t *testing.T) {
	sponsor, keeper := chain.PackageAddress("sponsor"), chain.PackageAddress("keeper")
	a1, a2, a3 := chain.PackageAddress("approver-1"), chain.PackageAddress("approver-2"), chain.PackageAddress("approver-3")
	alice, bob := chain.PackageAddress("alice"), chain.PackageAddress("bob")
	const lane = "stipends"

	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Contributor Stipends", "", 50000, 100, 1000, 50, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 50000, 30000, false)
	approvers := string(a1) + "," + string(a2) + "," + string(a3)

	// Configure validation and authorization.
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { Configure(cross(cur), id, lane, approvers, 2) }),
		"only the program sponsor can configure stipends")
	testing.SetOriginCaller(sponsor)
	for _, bad := range []struct {
		csv    string
		quorum int
		want   string
	}{
		{"", 1, "stipends requires 1 to 7 approvers and a quorum of 1 to the approver count"},
		{approvers, 0, "stipends requires 1 to 7 approvers and a quorum of 1 to the approver count"},
		{approvers, 4, "stipends requires 1 to 7 approvers and a quorum of 1 to the approver count"},
		{approvers + ",a,b,c,d,e", 2, "stipends requires 1 to 7 approvers and a quorum of 1 to the approver count"},
		{string(a1) + "," + string(a1), 1, "approvers must be distinct"},
		{string(a1) + ",g1bad", 1, "invalid Gno address"},
	} {
		wantAbort(t, revive(func() { Configure(cross(cur), id, lane, bad.csv, bad.quorum) }), bad.want)
	}
	Configure(cross(cur), id, lane, approvers, 2)
	cfg := GetConfig(id, lane)
	if cfg.Lane != lane || cfg.Quorum != 2 || len(cfg.Approvers) != 3 || cfg.Approvers[2] != a3 {
		t.Fatalf("unexpected config: %+v", cfg)
	}

	// Cannot propose while program is still a draft.
	testing.SetOriginCaller(a1)
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, alice, 20000, 30, 3, "Monthly stipend") }),
		"program is not active")

	// Open with 200,000 ugnot (50,000 reserve floor -> 150,000 general spendable).
	testing.SetOriginCaller(sponsor)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	treasury.Open(cross(cur), id)
	testing.IssueCoins(chain.PackageAddress(treasuryPath), chain.Coins{{Denom: budget.Denom, Amount: 200000}})
	testing.SetOriginSend(nil)

	// Non-approver cannot propose; bad inputs are refused.
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, alice, 20000, 30, 3, "Monthly stipend") }),
		"only a configured stipends approver can do that")
	testing.SetOriginCaller(a1)
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, alice, 0, 30, 3, "Zero") }), "amount must be positive")
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, alice, 20000, 0, 3, "Zero interval") }), "interval blocks must be positive")
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, alice, 20000, 30, 0, "Zero count") }), "payment count must be positive")
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, lane, chain.PackageAddress(treasuryPath), 20000, 30, 3, "Bad") }),
		"the treasury cannot be a schedule recipient")

	// Propose schedule #1 for alice: 20,000 ugnot every 30 blocks, 3 payments.
	sid := ProposeSchedule(cross(cur), id, lane, alice, 20000, 30, 3, "Core contributor stipend")
	if sid != 1 {
		t.Fatalf("expected schedule 1, got %d", sid)
	}
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, sid) }), "schedule is not approved yet")

	// Double vote refusal and quorum approval.
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { ApproveSchedule(cross(cur), id, lane, sid) }),
		"only a configured stipends approver can do that")
	testing.SetOriginCaller(a1)
	if st := ApproveSchedule(cross(cur), id, lane, sid); st != StatusPending {
		t.Fatalf("first approval got %s", st)
	}
	wantAbort(t, revive(func() { ApproveSchedule(cross(cur), id, lane, sid) }), "approver already voted")
	wantAbort(t, revive(func() { RejectSchedule(cross(cur), id, lane, sid) }), "approver already voted")
	testing.SetOriginCaller(a2)
	if st := ApproveSchedule(cross(cur), id, lane, sid); st != StatusActive {
		t.Fatalf("quorum approval got %s", st)
	}
	wantAbort(t, revive(func() { ApproveSchedule(cross(cur), id, lane, sid) }), "schedule is not pending")

	view := GetSchedule(id, lane, sid)
	if view.Status != StatusActive || view.NextDueHeight != 130 || view.PaidCount != 0 || view.DueNow {
		t.Fatalf("unexpected approved schedule: %+v", view)
	}

	// Self-pay refusal: approver a1 proposes a schedule paying a1; a1 cannot vote on it.
	testing.SetOriginCaller(a1)
	selfID := ProposeSchedule(cross(cur), id, lane, a1, 10000, 23351, 2, "Infra bill")
	wantAbort(t, revive(func() { ApproveSchedule(cross(cur), id, lane, selfID) }),
		"recipient cannot vote on their own schedule")
	wantAbort(t, revive(func() { RejectSchedule(cross(cur), id, lane, selfID) }),
		"recipient cannot vote on their own schedule")
	renderHas(t, Render(":"+number(id)+"/"+lane+"/"+number(selfID)),
		"Recipient · ineligible", "23,351 blocks (~1 day at ~3.7 s/block)")
	// Quorum rejection by a2 and a3 rejects the self-pay schedule cleanly.
	testing.SetOriginCaller(a2)
	if st := RejectSchedule(cross(cur), id, lane, selfID); st != StatusPending {
		t.Fatalf("first rejection got %s", st)
	}
	testing.SetOriginCaller(a3)
	if st := RejectSchedule(cross(cur), id, lane, selfID); st != StatusRejected {
		t.Fatalf("quorum rejection got %s", st)
	}
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, selfID) }), "schedule was rejected")

	// PayDue before due block is refused.
	testing.SetHeight(129)
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, sid) }), "payment is not due yet")
	if due := DueSchedules(id, lane); len(due) != 0 {
		t.Fatalf("expected no due schedules at 129, got %v", due)
	}

	// At block 130, permissionless keeper runs PayDue -> creates approved claim #1 for alice.
	testing.SetHeight(130)
	if due := DueSchedules(id, lane); len(due) != 1 || due[0] != sid {
		t.Fatalf("expected schedule 1 due at 130, got %v", due)
	}
	renderHas(t, Render(":"+number(id)+"/"+lane), "# Stipends · Contributor Stipends",
		"## Due payments", "$help&func=PayDue", "payment 1 of 3")
	renderHas(t, Render(""), "## Due payments", "Fund "+number(id)+" · "+lane)

	item1 := PayDue(cross(cur), id, lane, sid)
	if item1 != 1 {
		t.Fatalf("expected treasury item 1, got %d", item1)
	}
	// Early PayDue for payment #2 is immediately refused.
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, sid) }), "payment is not due yet")

	// Alice withdraws claim #1.
	testing.SetOriginCaller(alice)
	treasury.Withdraw(cross(cur), id, lane, item1)
	if balanceOf(alice) != 20000 {
		t.Fatalf("alice balance got %d, want 20000", balanceOf(alice))
	}

	// Advance past two intervals at once (block 195, still in period 0: 100..199).
	// Missed intervals catch up one-by-one: payment #2 pays (total period 0 = 40,000 <= 50,000),
	// then payment #3 (would make 60,000 > 50,000 period cap) is refused by the treasury!
	testing.SetHeight(195)
	testing.SetOriginCaller(keeper)
	item2 := PayDue(cross(cur), id, lane, sid)
	if item2 != 2 {
		t.Fatalf("expected treasury item 2, got %d", item2)
	}
	v2 := GetSchedule(id, lane, sid)
	if v2.PaidCount != 2 || v2.NextDueHeight != 190 || !v2.DueNow || v2.Status != StatusActive {
		t.Fatalf("expected catch-up state for payment 3, got %+v", v2)
	}
	// Third payment exceeds period 0 cap (50,000) and fails with treasury's message; state stays intact.
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, sid) }), "period cap exceeded")
	if vStill := GetSchedule(id, lane, sid); vStill.PaidCount != 2 || vStill.NextDueHeight != 190 {
		t.Fatalf("failed PayDue must not advance schedule: %+v", vStill)
	}

	// In period 1 (block 200), the retried PayDue succeeds and completes the schedule.
	testing.SetHeight(200)
	item3 := PayDue(cross(cur), id, lane, sid)
	if item3 != 3 {
		t.Fatalf("expected treasury item 3, got %d", item3)
	}
	v3 := GetSchedule(id, lane, sid)
	if v3.PaidCount != 3 || v3.Status != StatusCompleted || v3.NextDueHeight != 0 || v3.DueNow || len(v3.PaidItems) != 3 {
		t.Fatalf("expected completed schedule, got %+v", v3)
	}
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, sid) }), "schedule has no remaining payments")

	renderHas(t, Render(":"+number(id)+"/"+lane+"/"+number(sid)),
		"# Schedule 1", "**Status** completed", "**Paid so far** 3 of 3",
		"## Paid installments", "withdrawn", "claimable", "$help&func=Withdraw")

	// Alice withdraws remaining claims #2 and #3.
	testing.SetOriginCaller(alice)
	treasury.Withdraw(cross(cur), id, lane, item2)
	treasury.Withdraw(cross(cur), id, lane, item3)
	if balanceOf(alice) != 60000 {
		t.Fatalf("alice final balance got %d, want 60000", balanceOf(alice))
	}

	// Verify conservation in the treasury.
	prog := treasury.GetProgram(id)
	prog.Balance.AssertConserved()
	if prog.Balance.Funded != 200000 || prog.Balance.Paid != 60000 || prog.Balance.Available != 140000 ||
		prog.Balance.Reserved != 0 || prog.Balance.Claimable != 0 {
		t.Fatalf("unexpected program ledger: %+v", prog.Balance)
	}

	// Unused helper schedule for bob to verify StopSchedule.
	testing.SetOriginCaller(a1)
	bobID := ProposeSchedule(cross(cur), id, lane, bob, 10000, 10, 5, "RPC provider")
	ApproveSchedule(cross(cur), id, lane, bobID)
	testing.SetOriginCaller(a2)
	ApproveSchedule(cross(cur), id, lane, bobID)
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { StopSchedule(cross(cur), id, lane, bobID, "No authority") }),
		"only a configured approver or the program sponsor can stop a schedule")
	testing.SetOriginCaller(a3)
	StopSchedule(cross(cur), id, lane, bobID, "Moved to self-hosted node")
	testing.SetHeight(220)
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { PayDue(cross(cur), id, lane, bobID) }), "schedule was stopped")
	renderHas(t, Render(":"+number(id)+"/"+lane+"/"+number(bobID)),
		"**Status** stopped", "Moved to self-hosted node")
}

func TestEarmarkIsolationFreezeStopAndPrune(cur realm, t *testing.T) {
	sponsor, donor, keeper := chain.PackageAddress("sponsor2"), chain.PackageAddress("donor2"), chain.PackageAddress("keeper2")
	a1, a2 := chain.PackageAddress("s2-a1"), chain.PackageAddress("s2-a2")
	payee := chain.PackageAddress("payee2")

	testing.SetHeight(500)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Earmarked Stipends", "", 20000, 100, 1000, 50, 0)
	treasury.AddPolicy(cross(cur), id, "stipends", realmPath, 200000, 100000, false)
	treasury.AddPolicy(cross(cur), id, "other", realmPath, 200000, 100000, false)
	Configure(cross(cur), id, "stipends", string(a1)+","+string(a2), 1)
	Configure(cross(cur), id, "other", string(a1), 1)

	// Solo approver cannot propose a schedule paying themselves (leaves 0 eligible approvers < quorum 1).
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 50000}})
	treasury.Open(cross(cur), id)
	testing.IssueCoins(chain.PackageAddress(treasuryPath), chain.Coins{{Denom: budget.Denom, Amount: 50000}})
	testing.SetOriginSend(nil)

	// Donor earmarks 80,000 exclusively for "other".
	// General has 50,000 with 20,000 reserve floor -> only 30,000 spendable by "stipends".
	testing.SetOriginCaller(donor)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 80000}})
	treasury.Fund(cross(cur), id, "other")
	testing.IssueCoins(chain.PackageAddress(treasuryPath), chain.Coins{{Denom: budget.Denom, Amount: 80000}})
	testing.SetOriginSend(nil)

	renderHas(t, Render(":"+number(id)), "# Stipends · Fund "+number(id), "stipends", "other")

	testing.SetOriginCaller(a1)
	wantAbort(t, revive(func() { ProposeSchedule(cross(cur), id, "other", a1, 10000, 10, 2, "Self") }),
		"recipient leaves too few eligible approvers for quorum")

	// Schedule asking for 60,000 (general is 50,000, other earmark is 80,000 -> earmark isolation!).
	bigID := ProposeSchedule(cross(cur), id, "stipends", payee, 60000, 10, 2, "Too large for general")
	ApproveSchedule(cross(cur), id, "stipends", bigID)

	// Schedule asking for 40,000 (<= general 50,000, > general above floor 30,000 -> reserve floor!).
	floorID := ProposeSchedule(cross(cur), id, "stipends", payee, 40000, 10, 2, "Hits reserve floor")
	ApproveSchedule(cross(cur), id, "stipends", floorID)

	// Schedule asking for 25,000 (fits general above floor).
	okID := ProposeSchedule(cross(cur), id, "stipends", payee, 25000, 10, 2, "Monthly ops")
	ApproveSchedule(cross(cur), id, "stipends", okID)

	testing.SetHeight(510)
	testing.SetOriginCaller(keeper)
	// Earmark isolation: stipends cannot touch "other"'s 80,000 earmark.
	wantAbort(t, revive(func() { PayDue(cross(cur), id, "stipends", bigID) }),
		"funds are earmarked for another lane")
	// Reserve floor: stipends cannot dig into the 20,000 general reserve floor.
	wantAbort(t, revive(func() { PayDue(cross(cur), id, "stipends", floorID) }),
		"reserve floor exceeded")

	// Freezing the team in the treasury blocks PayDue immediately.
	testing.SetOriginCaller(sponsor)
	treasury.FreezeLane(cross(cur), id, "stipends")
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { PayDue(cross(cur), id, "stipends", okID) }), "lane is frozen")

	// Unfreeze (govDelay == 0 -> immediate) restores PayDue.
	testing.SetOriginCaller(sponsor)
	treasury.QueueUnfreezeLane(cross(cur), id, "stipends")
	testing.SetOriginCaller(keeper)
	itemID := PayDue(cross(cur), id, "stipends", okID)
	testing.SetOriginCaller(payee)
	treasury.Withdraw(cross(cur), id, "stipends", itemID)
	if balanceOf(payee) != 25000 {
		t.Fatalf("payee balance got %d, want 25000", balanceOf(payee))
	}

	// Sponsor can also stop an active schedule.
	testing.SetOriginCaller(sponsor)
	StopSchedule(cross(cur), id, "stipends", okID, "Program winding down")
	wantAbort(t, revive(func() { StopSchedule(cross(cur), id, "stipends", okID, "Again") }),
		"schedule is already closed")

	// Close program, redeem leftovers, verify conservation, and prune.
	treasury.CloseIssuance(cross(cur), id)
	treasury.FinalizeClose(cross(cur), id)
	donorRefund := treasury.Redeem(cross(cur), id, "")
	if donorRefund != 25000 {
		t.Fatalf("sponsor general refund got %d, want 25000", donorRefund)
	}
	testing.SetOriginCaller(donor)
	otherRefund := treasury.Redeem(cross(cur), id, "other")
	if otherRefund != 80000 {
		t.Fatalf("donor other earmark refund got %d, want 80000", otherRefund)
	}
	prog := treasury.GetProgram(id)
	prog.Balance.AssertConserved()
	if prog.Balance.Funded != 130000 || prog.Balance.Paid != 130000 || prog.Balance.Available != 0 ||
		prog.Balance.Reserved != 0 || prog.Balance.Claimable != 0 {
		t.Fatalf("final conservation check failed: %+v", prog.Balance)
	}

	// PruneClosed reclaims records.
	testing.SetOriginCaller(keeper)
	wantAbort(t, revive(func() { PruneClosed(cross(cur), id, "stipends") }),
		"only the program sponsor can prune stipends")
	testing.SetOriginCaller(sponsor)
	if pruned := PruneClosed(cross(cur), id, "stipends"); pruned != 3 {
		t.Fatalf("pruned %d schedules, want 3", pruned)
	}
	if !GetSchedule(id, "stipends", okID).Pruned || DueSchedules(id, "stipends") != nil {
		t.Fatal("pruned lane must report pruned")
	}
	renderHas(t, Render(":"+number(id)+"/stipends"), "Schedule records were pruned.")
	renderHas(t, Render(":"+number(id)+"/stipends/1"), "Schedule records were pruned.")
	renderHas(t, Render(":"+number(id)+"/other/9"), "Schedule not found.")
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, budget.Denom)
}

func wantAbort(t *testing.T, got any, want string) {
	t.Helper()
	if got != want {
		t.Errorf("abort got %v, want %q", got, want)
	}
}

func renderHas(t *testing.T, page string, parts ...string) {
	t.Helper()
	for _, part := range parts {
		if !strings.Contains(page, part) {
			t.Errorf("render missing %q in:\n%s", part, page)
		}
	}
}
