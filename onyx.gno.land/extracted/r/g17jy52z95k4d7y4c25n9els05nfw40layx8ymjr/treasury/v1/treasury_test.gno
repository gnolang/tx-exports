package treasury

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	founder   = testutils.TestAddress("founder")
	backup    = testutils.TestAddress("backup")
	guardAddr = testutils.TestAddress("guardAddr")
	vendor    = testutils.TestAddress("vendor")

	treasuryAddr = chain.PackageAddress("gno.land/r/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/treasury/v1")
)

func resetTreasury() {
	guard = nil
	initialized = false
	announcement = ""
	disburseSeq = 0
	totalFunded = 0
	totalSpent = 0
}

func setTime(unix int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unix, 0)
	testing.SetContext(ctx)
}

func attachCoins(addr address, ugnot int64) {
	testing.SetOriginCaller(addr)
	if ugnot > 0 {
		coins := chain.NewCoins(chain.NewCoin("ugnot", ugnot))
		testing.SetOriginSend(coins)
		testing.IssueCoins(treasuryAddr, coins)
	} else {
		testing.SetOriginSend(nil)
	}
}

func TestTreasuryAdminSuccessionEndToEnd(cur realm, t *testing.T) {
	resetTreasury()
	setTime(1_800_000_000)

	testing.SetRealm(testing.NewUserRealm(founder))
	attachCoins(founder, 0)
	Initialize(cross(cur), backup, guardAddr, 600, 300, "Guild v1 active")
	uassert.Equal(t, founder.String(), ActiveOwner())

	// Fund treasury with 5 GNOT
	testing.SetRealm(testing.NewUserRealm(founder))
	attachCoins(founder, 5_000_000)
	Fund(cross(cur))

	// Backup cannot disburse while founder is active
	testing.SetRealm(testing.NewUserRealm(backup))
	attachCoins(backup, 0)
	uassert.AbortsContains(t, cur, "unauthorized", func() {
		Disburse(cross(cur), vendor, 1_000_000, "premature")
	})

	// Founder disappears for 600s -> StartHandover -> 300s grace expires -> ClaimAdmin!
	setTime(1_800_000_600)
	testing.SetRealm(testing.NewUserRealm(backup))
	attachCoins(backup, 0)
	StartHandover(cross(cur))

	setTime(1_800_000_900)
	testing.SetRealm(testing.NewUserRealm(backup))
	attachCoins(backup, 0)
	ClaimAdmin(cross(cur))
	uassert.Equal(t, backup.String(), ActiveOwner())

	// New owner (backup) can now immediately disburse funds without redeploying the realm!
	vendorBefore := banker.NewReadonlyBanker().GetCoin(vendor, "ugnot")
	testing.SetRealm(testing.NewUserRealm(backup))
	attachCoins(backup, 0)
	Disburse(cross(cur), vendor, 2_000_000, "post-handover grant")
	uassert.Equal(t, int64(2_000_000), banker.NewReadonlyBanker().GetCoin(vendor, "ugnot")-vendorBefore)

	rendered := Render("")
	uassert.True(t, strings.Contains(rendered, "Vigil Immortal Treasury"))
	uassert.True(t, strings.Contains(rendered, backup.String()))
}
