package custom_policy

import (
	"chain"
	"testing"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

func TestMicroGrantCreatesAClaim(cur realm, t *testing.T) {
	sponsor := chain.PackageAddress("sponsor")
	approver := chain.PackageAddress("approver")
	recipient := chain.PackageAddress("recipient")
	testing.SetOriginCaller(sponsor)
	testing.SetHeight(100)
	programID := treasury.CreateProgram(cross(cur), "Community grants", "", 5000, 20, 20, 5, 0)
	treasury.AddPolicy(cross(cur), programID, "micro-grants", realmPath, 100000, 25000, false)
	treasury.AddPolicy(cross(cur), programID, "materials", realmPath, 100000, 25000, false)
	Configure(cross(cur), programID, "micro-grants", approver)
	Configure(cross(cur), programID, "materials", sponsor)
	testing.SetOriginSend(chain.Coins{{Denom: budget.Denom, Amount: 50000}})
	treasury.Open(cross(cur), programID)
	testing.SetOriginSend(nil)
	testing.SetOriginCaller(approver)
	if err := revive(func() { ApproveGrant(cross(cur), programID, "micro-grants", approver, 1, "") }); err != "approver cannot award their own grant" {
		t.Fatalf("self-grant outcome: %v", err)
	}
	if err := revive(func() { ApproveGrant(cross(cur), programID, "materials", recipient, 1, "") }); err != "only the configured micro-grant approver can award grants" {
		t.Fatalf("lane authorization outcome: %v", err)
	}
	id := ApproveGrant(cross(cur), programID, "micro-grants", recipient, 20000, "Seed packets")
	claim := treasury.GetClaim(programID, "micro-grants", id)
	if id != 1 || !claim.Exists || claim.Recipient != recipient || claim.Amount != 20000 || claim.Paid {
		t.Fatalf("unexpected grant claim: %+v", claim)
	}
	testing.SetOriginCaller(sponsor)
	other := ApproveGrant(cross(cur), programID, "materials", recipient, 5000, "Tools")
	if other != 1 || treasury.GetClaim(programID, "materials", other).Amount != 5000 {
		t.Fatal("each pinned lane should allocate its own claim sequence")
	}
}
