package dao_sponsor

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/maintenance/v5"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5"
)

func TestDAOFundsManagesAndWithdraws(cur realm, t *testing.T) {
	executor = chain.PackageAddress("dao-executor")
	coordinator, next := chain.PackageAddress("coordinator"), chain.PackageAddress("next-coordinator")
	r1, r2 := chain.PackageAddress("reviewer-1"), chain.PackageAddress("reviewer-2")
	dao := chain.PackageAddress(realmPath)
	reviewers := string(r1) + "," + string(r2)
	testing.SetHeight(100)
	testing.SetOriginCaller(r1)
	err := revive(func() {
		CreateAndOpen(cross(cur), "Bridge DAO", maintenance.PolicyPath(), coordinator, reviewers, 2, 500)
	})
	if err != "only the DAO executor can authorize this action" {
		t.Fatalf("unauthorized opening: %v", err)
	}
	testing.SetOriginCaller(executor)
	testing.IssueCoins(dao, chain.Coins{{Denom: budget.Denom, Amount: 1000}})
	id := CreateAndOpen(cross(cur), "Bridge DAO", maintenance.PolicyPath(), coordinator, reviewers, 2, 500)
	Contribute(cross(cur), id, 100)
	view := treasury.GetProgram(id)
	if view.Sponsor != dao || view.Status != treasury.Active || view.Balance.Available != 600 {
		t.Fatalf("unexpected DAO program: %+v", view)
	}
	RotateCoordinator(cross(cur), id, next)
	if maintenance.GetRoles(id, lane).Coordinator != next {
		t.Fatal("the sponsor realm must be able to rotate its coordinator")
	}
	testing.SetOriginCaller(next)
	proof := "29b3d9914b5af7272b4a89af0a9427ff6dc8ee75cf28739414fc2a46372fd38f"
	item, _ := maintenance.SubmitMilestone(cross(cur), id, lane, dao, 100, 10, proof, "DAO expense")
	digest := maintenance.GetMilestone(id, lane, item).Evidence
	testing.SetOriginCaller(r1)
	maintenance.Vote(cross(cur), id, lane, item, digest, true)
	testing.SetOriginCaller(r2)
	maintenance.Vote(cross(cur), id, lane, item, digest, true)
	testing.SetOriginCaller(executor)
	Withdraw(cross(cur), id, lane, item)
	CloseIssuance(cross(cur), id)
	treasury.FinalizeClose(cross(cur), id)
	if refunded := Redeem(cross(cur), id, ""); refunded != 500 {
		t.Fatalf("DAO redeem got %d, want 500", refunded)
	}
	if view := treasury.GetProgram(id); view.Balance.Paid != 600 || view.Balance.Claimable != 0 ||
		banker.NewReadonlyBanker().GetCoin(dao, budget.Denom) != 1000 {
		t.Fatalf("claim and refund did not return to the DAO: %+v", view)
	}
}
