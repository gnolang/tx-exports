package tavernbounty

import (
	"chain"
	"strings"
	"testing"
)

func TestBountyLifecycle(t *testing.T) {
	creator := address("g1creator00000000000000000000000000000001")
	hunter := address("g1hunter000000000000000000000000000000002")
	rlm := testing.NewCodeRealm("gno.land/r/g1frakh6ueq09ya275ymjwhvwjxwrpz234wr39xu/tavernbounty")
	testing.SetRealm(rlm)

	// 1. Post a bounty with 5 GNOT escrowed
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000000)))
	testing.IssueCoins(rlm.Address(), chain.NewCoins(chain.NewCoin("ugnot", 5000000)))

	id := PostBounty(cross, "Build Onyx Explorer Widget", "code", "Create a lightweight status widget for Onyx testnet.")
	if id != 1 {
		t.Fatalf("expected id 1, got %d", id)
	}
	if totalEscrow != 5000000 {
		t.Fatalf("expected escrow 5000000, got %d", totalEscrow)
	}

	// 2. Hunter submits proof
	testing.SetOriginCaller(hunter)
	testing.SetOriginSend(chain.Coins{})
	SubmitProof(cross, id, "https://github.com/BGBug22/onyx-widget")
	if bounties[0].Status != StatusSubmitted {
		t.Fatalf("expected SUBMITTED, got %s", bounties[0].Status)
	}

	// 3. Creator approves and pays
	testing.SetOriginCaller(creator)
	ApproveAndPay(cross, id)
	if bounties[0].Status != StatusCompleted {
		t.Fatalf("expected COMPLETED, got %s", bounties[0].Status)
	}
	if totalEscrow != 0 || totalPaid != 5000000 {
		t.Fatalf("unexpected accounting: escrow=%d paid=%d", totalEscrow, totalPaid)
	}

	// 4. Verify Render output
	out := Render("")
	if !strings.Contains(out, "TavernBounty") || !strings.Contains(out, "Build Onyx Explorer Widget") || !strings.Contains(out, "5.00 GNOT") {
		t.Fatalf("unexpected render output:\n%s", out)
	}
}

func TestCancelBounty(t *testing.T) {
	creator := address("g1creator00000000000000000000000000000003")
	rlm := testing.NewCodeRealm("gno.land/r/g1frakh6ueq09ya275ymjwhvwjxwrpz234wr39xu/tavernbounty")
	testing.SetRealm(rlm)
	testing.SetOriginCaller(creator)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	testing.IssueCoins(rlm.Address(), chain.NewCoins(chain.NewCoin("ugnot", 2000000)))

	id := PostBounty(cross, "Write Tavern Lore", "lore", "Short story about Gno builders.")
	CancelBounty(cross, id)
	if bounties[id-1].Status != StatusCancelled {
		t.Fatalf("expected CANCELLED, got %s", bounties[id-1].Status)
	}
}
