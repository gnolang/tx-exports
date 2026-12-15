package mandate_demo

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nym-terrakin009/mandate"
)

var cur realm

func resetDemoState() {
	bounties = avl.NewTree()
	bountySeq = seqid.ID(0)
	bountyOrder = nil
}

func TestCrossRealmDisburseBounty_AllowedAndBlocked(cur realm, t *testing.T) {
	resetDemoState()

	owner := testutils.TestAddress("demo_owner")
	agent := testutils.TestAddress("demo_agent")
	contrib := testutils.TestAddress("demo_contrib")
	demoAddr := cur.Address()

	// 1. Owner creates a Mandate vault and assigns agent mandate allowing up to 400k ugnot on "bounty_payout"
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginCaller(owner)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 1_000_000)))
	testing.SetHeight(100)
	vid := mandate.CreateVault(cross(cur), "Demo Vault")

	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(101)
	mandate.IssueMandate(cross(cur), vid, agent, "Bounty Agent", 400_000, 500_000, 100, 800_000, contrib.String(), "bounty_payout", false, 0)

	// 2. Sponsor creates two bounties: b1 (300k, within auto-cap) and b2 (600k, exceeds hard-cap)
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 300_000)))
	testing.SetHeight(102)
	testing.IssueCoins(demoAddr, chain.NewCoins(chain.NewCoin("ugnot", 300_000)))
	b1 := CreateBounty(cross(cur), "Fix Parser", 300_000, vid)

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 600_000)))
	testing.SetHeight(103)
	testing.IssueCoins(demoAddr, chain.NewCoins(chain.NewCoin("ugnot", 600_000)))
	b2 := CreateBounty(cross(cur), "Huge Over-Cap Task", 600_000, vid)

	// 3. Agent disburses b1 -> succeeds cross-realm!
	testing.SetRealm(testing.NewUserRealm(agent))
	testing.SetOriginCaller(agent)
	testing.SetOriginSend(chain.Coins{})
	testing.SetHeight(104)
	receipt := DisburseBounty(cross(cur), b1, contrib)
	uassert.True(t, strings.HasPrefix(receipt, "a"))

	bnk := banker.NewReadonlyBanker()
	uassert.Equal(t, int64(300_000), bnk.GetCoin(contrib, "ugnot"))

	// 4. Agent tries to disburse b2 -> Mandate blocks it, bounty stays OPEN, balance untouched!
	testing.SetHeight(105)
	uassert.AbortsWithMessage(t, cur, "mandate blocked disbursement: DENY (EXCEEDS_HARD_CAP)", func() {
		DisburseBounty(cross(cur), b2, contrib)
	})
	uassert.Equal(t, int64(300_000), bnk.GetCoin(contrib, "ugnot"))

	// 5. Render check
	out := Render("")
	uassert.True(t, strings.Contains(out, "Fix Parser"))
	uassert.True(t, strings.Contains(out, BountyPaid))
	uassert.True(t, strings.Contains(out, BountyOpen))
}
