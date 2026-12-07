package reimbursements

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const proof = "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"

func TestExpenseDualControlAndRoleRotation(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	clerk, finance := chain.PackageAddress("clerk"), chain.PackageAddress("finance")
	recipient := chain.PackageAddress("recipient")
	newClerk, newFinance := chain.PackageAddress("new-clerk"), chain.PackageAddress("new-finance")
	const lane = "running-costs"
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	programID := treasury.CreateProgram(cross(cur), "Town operating costs", "", 0, 100, 200, 60, 0)
	treasury.AddPolicy(cross(cur), programID, lane, realmPath, 500, 400, false)
	testing.SetOriginCaller(clerk)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, clerk, finance) }),
		"only the program sponsor can configure reimbursements")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, clerk, clerk) }), "expense clerk and finance officer must be distinct")
	Configure(cross(cur), programID, lane, clerk, finance)
	wantAbort(t, revive(func() { Configure(cross(cur), programID, lane, clerk, finance) }),
		"policy registration requires an unregistered lane in a draft or active program")
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 500}})
	treasury.Open(cross(cur), programID)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(finance)
	wantAbort(t, revive(func() { SubmitExpense(cross(cur), programID, lane, recipient, 100, 40, proof, "") }), "only the expense clerk can submit")
	testing.SetOriginCaller(clerk)
	wantAbort(t, revive(func() { SubmitExpense(cross(cur), programID, lane, finance, 100, 40, proof, "") }), "finance officer cannot be the recipient")
	wantAbort(t, revive(func() { SubmitExpense(cross(cur), programID, lane, recipient, 100, 40, "invalid", "") }),
		"evidence must be a lowercase SHA-256 digest")
	item, available := SubmitExpense(cross(cur), programID, lane, recipient, 100, 40, proof, "Supplies & fees")
	expense := GetExpense(programID, lane, item)
	if item != 1 || available != 400 || expense.Evidence != budget.EvidenceCommitment(programID, lane, 1, proof) ||
		expense.Reservation.Memo != "Supplies & fees" || expense.SubmittedBy != clerk {
		t.Fatalf("unexpected expense: %+v", expense)
	}
	path := number(programID) + "/" + lane
	renderHas(t, Render(path), "Submitter", "Finance approver", "$help&func=SubmitExpense", "$help&func=RotateRoles")
	renderHas(t, Render(path+"/1"), "$help&func=Decide", "$help&func=DecidePartial", "$help&func=CancelExpense")
	wantAbort(t, revive(func() { Decide(cross(cur), programID, lane, item, expense.Evidence, true) }), "only the finance officer can decide")
	wantAbort(t, revive(func() { RotateRoles(cross(cur), programID, lane, newClerk, newFinance) }),
		"only the program sponsor can rotate reimbursement roles")

	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), programID, lane, newClerk, recipient)
	testing.SetOriginCaller(recipient)
	wantAbort(t, revive(func() { Decide(cross(cur), programID, lane, item, expense.Evidence, true) }), "finance officer cannot be the recipient")
	renderHas(t, Render(path+"/1"), "current finance approver is this expense's recipient")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { RotateRoles(cross(cur), programID, lane, newClerk, newClerk) }), "expense clerk and finance officer must be distinct")
	RotateRoles(cross(cur), programID, lane, newClerk, newFinance)
	if GetRoles(programID, lane) != (Roles{Lane: lane, Clerk: newClerk, FinanceOfficer: newFinance}) {
		t.Fatal("both new roles must be returned in the query")
	}
	testing.SetOriginCaller(finance)
	wantAbort(t, revive(func() { Decide(cross(cur), programID, lane, item, expense.Evidence, true) }), "only the finance officer can decide")
	testing.SetOriginCaller(newFinance)
	wantAbort(t, revive(func() { Decide(cross(cur), programID, lane, item, proof, true) }), "expense evidence does not match")
	if Decide(cross(cur), programID, lane, item, expense.Evidence, true) != treasury.Approved {
		t.Fatal("new finance officer must be able to approve the pending expense")
	}
	wantAbort(t, revive(func() { Decide(cross(cur), programID, lane, item, expense.Evidence, false) }), "expense already decided")
	testing.SetOriginCaller(newClerk)
	wantAbort(t, revive(func() { CancelExpense(cross(cur), programID, lane, item) }), "expense already decided")

	rejected, _ := SubmitExpense(cross(cur), programID, lane, recipient, 200, 40, proof, "Duplicated invoice")
	testing.SetOriginCaller(newFinance)
	if Decide(cross(cur), programID, lane, rejected, GetExpense(programID, lane, rejected).Evidence, false) != treasury.Rejected {
		t.Fatal("finance officer's rejection must release the hold")
	}
	testing.SetOriginCaller(newClerk)
	canceled, _ := SubmitExpense(cross(cur), programID, lane, recipient, 200, 40, proof, "")
	testing.SetOriginCaller(clerk)
	wantAbort(t, revive(func() { CancelExpense(cross(cur), programID, lane, canceled) }), "only the expense clerk can cancel")
	testing.SetOriginCaller(newClerk)
	CancelExpense(cross(cur), programID, lane, canceled)
	if expense := GetExpense(programID, lane, canceled); expense.Reservation.Status != treasury.Canceled || expense.Decision != "" {
		t.Fatalf("unexpected canceled expense: %+v", expense)
	}
	if treasury.GetLanePeriodUsage(programID, lane, 0) != 100 || treasury.GetProgram(programID).Balance.Claimable != 100 {
		t.Fatal("only the approved item should retain its period charge and claim")
	}
}

func TestExpenseDecisionBindsOriginalClerkAndPartial(cur realm, t *testing.T) {
	const lane = "running-costs"
	sponsor := chain.PackageAddress("sponsor")
	clerk := testing.NewCodeRealm("gno.land/r/demo/expense_clerk/v1")
	finance, recipient := chain.PackageAddress("finance"), chain.PackageAddress("recipient")
	nextClerk, nextFinance := chain.PackageAddress("next-clerk"), chain.PackageAddress("next-finance")
	id := configureReimbursementLane(cur, sponsor, lane, clerk.Address(), finance)
	treasuryAddr := chain.PackageAddress("gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6")
	coins := chain.Coins{{Denom: budget.Denom, Amount: 500}}
	testing.IssueCoins(treasuryAddr, coins)
	testing.SetOriginSend(coins)
	treasury.Open(cross(cur), id)
	testing.SetOriginSend(nil)

	testing.SetRealm(clerk)
	itemID, _ := SubmitExpense(cross(cur), id, lane, recipient, 100, 40, proof, "Supplies")
	expense := GetExpense(id, lane, itemID)
	if expense.SubmittedBy != clerk.Address() {
		t.Fatalf("expense should record the submitting realm address: %+v", expense)
	}
	wantAbort(t, revive(func() { RotateRoles(cross(cur), id, lane, nextClerk, nextFinance) }),
		"only the program sponsor can rotate reimbursement roles")

	path := number(id) + "/" + lane + "/" + number(itemID)
	for _, conflict := range []struct {
		officer runtime.Realm
		role    string
	}{
		{testing.NewUserRealm(recipient), "recipient"},
		{clerk, "submitting clerk"},
	} {
		testing.SetOriginCaller(sponsor)
		RotateRoles(cross(cur), id, lane, nextClerk, conflict.officer.Address())
		testing.SetRealm(conflict.officer)
		for _, approve := range []bool{true, false} {
			wantAbort(t, revive(func() { Decide(cross(cur), id, lane, itemID, expense.Evidence, approve) }),
				"finance officer cannot be the "+conflict.role)
		}
		wantAbort(t, revive(func() { DecidePartial(cross(cur), id, lane, itemID, expense.Evidence, 60, "Cut") }),
			"finance officer cannot be the "+conflict.role)
		if got := GetExpense(id, lane, itemID); got != expense {
			t.Fatalf("blocked decisions changed the expense: %+v", got)
		}
		page := Render(path)
		if !strings.Contains(page, "**Submitted by** "+string(clerk.Address())) ||
			!strings.Contains(page, "current finance approver is this expense's "+conflictLabel(conflict.role)) ||
			strings.Contains(page, "$help&func=Decide") || !strings.Contains(page, "$help&func=CancelExpense") {
			t.Fatalf("unexpected expense page with a conflicted finance officer:\n%s", page)
		}
	}

	testing.SetOriginCaller(nextClerk)
	otherID, _ := SubmitExpense(cross(cur), id, lane, recipient, 80, 40, proof, "Travel")
	other := GetExpense(id, lane, otherID)
	if other.SubmittedBy != nextClerk {
		t.Fatalf("each expense should record its own clerk: %+v", other)
	}
	testing.SetRealm(clerk)
	if Decide(cross(cur), id, lane, otherID, other.Evidence, false) != treasury.Rejected {
		t.Fatal("the former clerk should be able to reject an expense filed by the current clerk")
	}

	testing.SetOriginCaller(sponsor)
	RotateRoles(cross(cur), id, lane, nextClerk, nextFinance)
	testing.SetOriginCaller(nextFinance)
	wantAbort(t, revive(func() { DecidePartial(cross(cur), id, lane, itemID, expense.Evidence, 60, "") }),
		"partial approval requires a note")
	if DecidePartial(cross(cur), id, lane, itemID, expense.Evidence, 60, "Verified receipt subtotal") != treasury.Approved {
		t.Fatal("DecidePartial must return approved")
	}
	got := GetExpense(id, lane, itemID)
	if got.Decision != treasury.Approved || got.ApprovedAmount != 60 || got.Reason != "Verified receipt subtotal" ||
		got.Reservation.Amount != 60 || got.Reservation.Requested != 100 {
		t.Fatalf("unexpected partially decided expense: %+v", got)
	}
	if treasury.GetLanePeriodUsage(id, lane, 0) != 60 || treasury.GetProgram(id).Balance.Available != 440 {
		t.Fatalf("partial decision must release 40 back to available and period usage")
	}
	renderHas(t, Render(path), "Partial approval", "Verified receipt subtotal")

	// PruneClosed works once UnpaidClaims == 0 even while unredeemed refund pool remains claimable.
	testing.SetOriginCaller(recipient)
	treasury.Withdraw(cross(cur), id, lane, itemID)
	testing.SetOriginCaller(sponsor)
	treasury.CloseIssuance(cross(cur), id)
	treasury.FinalizeClose(cross(cur), id)
	if count := PruneClosed(cross(cur), id, lane); count != 2 {
		t.Fatalf("pruned %d expenses, want 2", count)
	}
	if !GetExpense(id, lane, itemID).Pruned {
		t.Fatal("pruned lane must report Pruned=true")
	}
}

func TestExpenseLanesAndRealmClerk(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	clerk := testing.NewCodeRealm("gno.land/r/demo/expense_clerk/v1")
	finance, anotherFinance := chain.PackageAddress("finance"), chain.PackageAddress("finance-two")
	recipient, outsider := chain.PackageAddress("recipient"), chain.PackageAddress("outsider")
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Operating costs", "", 0, 20, 100, 20, 0)
	for _, lane := range []string{"supplies", "utilities"} {
		treasury.AddPolicy(cross(cur), id, lane, realmPath, 100, 100, false)
	}
	Configure(cross(cur), id, "supplies", clerk.Address(), finance)
	Configure(cross(cur), id, "utilities", clerk.Address(), anotherFinance)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 200}})
	treasury.Open(cross(cur), id)
	testing.SetRealm(clerk)
	wantAbort(t, revive(func() { SubmitExpense(cross(cur), id, "supplies", recipient, 50, 10, proof, "") }), "unexpected attached coins")
	testing.SetOriginSend(nil)
	supplies, _ := SubmitExpense(cross(cur), id, "supplies", recipient, 50, 10, proof, "")
	utilities, _ := SubmitExpense(cross(cur), id, "utilities", recipient, 30, 10, proof, "")
	testing.SetOriginCaller(finance)
	wantAbort(t, revive(func() { Decide(cross(cur), id, "utilities", utilities, proof, true) }), "only the finance officer can decide")
	if supplies != 1 || utilities != 1 || Decide(cross(cur), id, "supplies", supplies, GetExpense(id, "supplies", supplies).Evidence, false) != treasury.Rejected {
		t.Fatal("each expense lane must have its own IDs and roles")
	}
	testing.SetOriginCaller(outsider)
	wantAbort(t, revive(func() { PruneClosed(cross(cur), id, "supplies") }), "only the program sponsor can prune reimbursements")
	testing.SetOriginCaller(sponsor)
	wantAbort(t, revive(func() { PruneClosed(cross(cur), id, "supplies") }), "pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
}

func configureReimbursementLane(cur realm, sponsor address, lane string, clerk, finance address) int64 {
	testing.SetHeight(100)
	testing.SetOriginCaller(sponsor)
	id := treasury.CreateProgram(cross(cur), "Town operating costs", "", 0, 100, 200, 60, 0)
	treasury.AddPolicy(cross(cur), id, lane, realmPath, 500, 400, false)
	Configure(cross(cur), id, lane, clerk, finance)
	return id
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
			t.Errorf("render missing %q", part)
		}
	}
}
