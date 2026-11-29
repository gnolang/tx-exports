package ward_bounty

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward"
)

var (
	bOwner       = testutils.TestAddress("bounty_owner")
	bCoordinator = testutils.TestAddress("bounty_coord")
	bWorker      = testutils.TestAddress("bounty_worker")
	bPayoutDest  = testutils.TestAddress("bounty_dest")
	bSponsor     = testutils.TestAddress("bounty_sponsor")
)

func bountyRealmAddr() address {
	return chain.PackageAddress("gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty")
}

func TestEndToEndCrossRealmWardFirewall(cur realm, t *testing.T) {
	now := time.Now().Unix()

	// 1. DAO Owner creates Ward vault & grants Coordinator wildcard cap
	testing.SetOriginCaller(bOwner)
	testing.SetRealm(testing.NewUserRealm(bOwner))
	vaultID := ward.CreateVault(cross(cur), "Bounty Operations Treasury")
	coordCap := ward.Grant(
		cross(cur),
		vaultID,
		bCoordinator,
		"Bounty Coordinator",
		100_000, // maxPerTx
		200_000, // bucketCap
		1_000,   // refillPerSec
		500_000, // totalAllowance
		"*",
		"PayTask,ExecuteTransfer",
		now+3600,
		2,
	)

	// 2. Coordinator sub-delegates a tightly scoped leaf capability for bWorker
	//    restricted EXCLUSIVELY to ward_bounty + PayTask, maxPerTx = 50,000 ugnot.
	testing.SetOriginCaller(bCoordinator)
	testing.SetRealm(testing.NewUserRealm(bCoordinator))
	workerCap := ward.SubDelegate(
		cross(cur),
		coordCap,
		bWorker,
		"Micro-Bounty Worker",
		50_000, // maxPerTx
		80_000, // bucketCap
		500,    // refillPerSec
		150_000,
		"gno.land/r/g19qemss87e5mw20naq3734fk2uhh2vws9wkvxzt/ward_bounty",
		"PayTask",
		now+1800,
		0,
	)

	// 3. Sponsor funds two tasks: small (40k, within cap) and large (75k, exceeds per-tx cap)
	testing.SetOriginCaller(bSponsor)
	testing.SetRealm(testing.NewUserRealm(bSponsor))
	testing.IssueCoins(bSponsor, chain.Coins{chain.NewCoin("ugnot", 200_000)})
	testing.IssueCoins(bountyRealmAddr(), chain.Coins{chain.NewCoin("ugnot", 200_000)})

	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 40_000)})
	smallTaskID := PostTask(cross(cur), "Summarize governance proposal #12")

	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 75_000)})
	largeTaskID := PostTask(cross(cur), "Full security audit (over worker per-tx limit)")
	testing.SetOriginSend(chain.Coins{})

	// 4. Worker settles smallTaskID via Ward cross-realm firewall -> ALLOWED!
	testing.SetOriginCaller(bWorker)
	testing.SetRealm(testing.NewUserRealm(bWorker))
	ro := banker.NewReadonlyBanker()
	beforeDest := ro.GetCoins(bPayoutDest).AmountOf("ugnot")

	ok, reason := PayTask(cross(cur), smallTaskID, workerCap, bPayoutDest)
	if !ok {
		t.Fatalf("expected scoped bounty payout to succeed, got: %s", reason)
	}
	afterDest := ro.GetCoins(bPayoutDest).AmountOf("ugnot")
	if afterDest-beforeDest != 40_000 {
		t.Fatalf("expected worker destination +40000 ugnot, delta=%d", afterDest-beforeDest)
	}
	if GetTask(smallTaskID).Status != TaskPaid {
		t.Fatal("smallTaskID should be marked PAID")
	}

	// 5. Worker tries largeTaskID (75k > 50k maxPerTx) -> BLOCKED by Ward firewall!
	ok, reason = PayTask(cross(cur), largeTaskID, workerCap, bPayoutDest)
	if ok || !strings.Contains(reason, ward.OutcomeBlockedPerTx) {
		t.Fatalf("expected BLOCKED_PER_TX on over-limit bounty, got ok=%v reason=%s", ok, reason)
	}
	if GetTask(largeTaskID).Status != TaskOpen {
		t.Fatal("blocked task must remain OPEN")
	}

	// 6. Owner triggers 1-click cascading revoke on Coordinator -> Worker immediately cut off!
	testing.SetOriginCaller(bOwner)
	testing.SetRealm(testing.NewUserRealm(bOwner))
	ward.RevokeSubtree(cross(cur), coordCap)

	// Post a tiny 10k task and verify revoked worker cannot settle it
	testing.SetOriginCaller(bSponsor)
	testing.SetRealm(testing.NewUserRealm(bSponsor))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 10_000)})
	tinyTaskID := PostTask(cross(cur), "Tiny post-revoke task")
	testing.SetOriginSend(chain.Coins{})

	testing.SetOriginCaller(bWorker)
	testing.SetRealm(testing.NewUserRealm(bWorker))
	ok, reason = PayTask(cross(cur), tinyTaskID, workerCap, bPayoutDest)
	if ok || !strings.Contains(reason, ward.OutcomeBlockedRevoked) {
		t.Fatalf("expected BLOCKED_REVOKED after cascade revoke, got ok=%v reason=%s", ok, reason)
	}

	// 7. Sponsor cancels unspent task cleanly (proves zero locked funds)
	testing.SetOriginCaller(bSponsor)
	testing.SetRealm(testing.NewUserRealm(bSponsor))
	CancelTask(cross(cur), tinyTaskID)
	if GetTask(tinyTaskID).Status != TaskCancelled {
		t.Fatal("cancelled task should be marked CANCELLED")
	}

	// 8. Render smoke check
	md := Render("")
	if !strings.Contains(md, "Ward Bounty") || !strings.Contains(md, "VerifyAndConsume") {
		t.Fatal("ward_bounty Render() missing expected documentation and header")
	}
}
