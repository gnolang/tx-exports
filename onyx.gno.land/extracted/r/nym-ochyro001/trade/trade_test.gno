package trade

import (
	"chain"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/gnoswap/gns"
)

func assertAbortsContains(t *testing.T, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort containing %q, but function succeeded", substr)
	}
	msg := ""
	switch v := r.(type) {
	case string:
		msg = v
	case error:
		msg = v.Error()
	default:
		msg = "non-string panic"
	}
	if !strings.Contains(msg, substr) {
		t.Fatalf("expected abort containing %q, got %q", substr, msg)
	}
}

func TestTradeVaultEndToEnd(cur realm, t *testing.T) {
	owner := testutils.TestAddress("owner")
	bot := testutils.TestAddress("bot")
	stranger := testutils.TestAddress("stranger")
	tradeRealmAddr := chain.PackageAddress("gno.land/r/nym-ochyro001/trade")

	// Fund owner with 20.00 wugnot and approve trade vault realm
	wugnot.MintForTest(owner, 20_000_000)
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	wugnot.Approve(cross(cur), tradeRealmAddr, 10_000_000)

	// 1. Owner creates vault funded with 10.00 GNOT (wugnot)
	vid := CreateVault(cross(cur), "My GnoSwap Bot Vault", 10_000_000)
	uassert.Equal(t, "v1", vid)

	v := mustGetVault(vid)
	uassert.Equal(t, int64(10_000_000), v.WugnotBalance)
	uassert.Equal(t, int64(0), v.GnsBalance)

	// 2. Owner issues a Trade-Only Bot Key (2 GNOT max/trade, 5 GNOT/day, 2% slippage, GNOT/GNS only)
	GrantBotKey(
		cross(cur),
		vid,
		bot,
		"GnoSwap DCA Bot",
		2_000_000, // 2.00 GNOT max per trade
		5_000_000, // 5.00 GNOT daily rolling volume
		17280,     // 24h window
		0,         // 0 cooldown for test speed
		9_000_000, // future expiry
		200,       // 2.00% max slippage
		"GNOT/GNS,GNS/GNOT",
	)

	// 3. Dry-run quote works for allowed pair
	sim := SimulateBotSwap(vid, string(bot), "GNOT", "GNS", 1_000_000)
	uassert.True(t, strings.Contains(sim, `"allowed":true`))
	uassert.True(t, strings.Contains(sim, `"quotedOut":3960000`))

	// 4. Bot executes a REAL GnoSwap trade: 1.00 GNOT -> 3.96 GNS (stays locked inside vault!)
	testing.SetOriginCaller(bot)
	testing.SetRealm(testing.NewUserRealm(bot))
	res := BotSwap(cross(cur), vid, "GNOT", "GNS", 1_000_000, 3_800_000, "DCA buy GNS")
	uassert.True(t, strings.HasPrefix(res, "SWAPPED:"))
	uassert.Equal(t, int64(9_000_000), v.WugnotBalance)
	uassert.Equal(t, int64(3_960_000), v.GnsBalance)
	uassert.Equal(t, int64(0), gns.BalanceOf(bot)) // Bot holds 0 coins!

	// 4b. Bot swaps GNS -> GNOT: 1.96 GNS -> ~0.49 GNOT (counts GNOT-equivalent ~0.49 GNOT, NOT 1.96!)
	res2 := BotSwap(cross(cur), vid, "GNS", "GNOT", 1_960_000, 400_000, "Take profit back to GNOT")
	uassert.True(t, strings.HasPrefix(res2, "SWAPPED:"))
	uassert.Equal(t, int64(2_000_000), v.GnsBalance)
	uassert.True(t, v.WugnotBalance > 9_400_000)
	// Confirm totalVolume is ~1.49 GNOT (1.00 + ~0.49), NOT 2.96 GNOT!
	uassert.True(t, v.TotalVolume < 1_600_000)

	// 4c. Anti-sandwich / caller slippage protection rejects unreasonable minAmountOut
	assertAbortsContains(t, "ERR_SLIPPAGE_EXCEEDED", func() {
		BotSwap(cross(cur), vid, "GNOT", "GNS", 500_000, 9_999_999, "sandwich guard")
	})

	// 5. CRITICAL SECURITY CHECK: Hacked Bot tries to Withdraw GNOT or GNS -> BLOCKED!
	assertAbortsContains(t, "ERR_WITHDRAW_FORBIDDEN", func() {
		Withdraw(cross(cur), vid, "GNOT", 1_000_000)
	})
	assertAbortsContains(t, "ERR_WITHDRAW_FORBIDDEN", func() {
		Withdraw(cross(cur), vid, "GNS", 1_000_000)
	})

	// 6. Bot tries unapproved rug-pull token -> BLOCKED!
	assertAbortsContains(t, "ERR_PAIR_DENIED", func() {
		BotSwap(cross(cur), vid, "GNOT", "RUGTOKEN", 500_000, 1, "scam swap")
	})

	// 7. Bot tries trade over per-trade cap (3.00 GNOT > 2.00 GNOT) -> BLOCKED!
	assertAbortsContains(t, "ERR_TX_CAP", func() {
		BotSwap(cross(cur), vid, "GNOT", "GNS", 3_000_000, 1, "oversized trade")
	})

	// 8. Stranger cannot trade or withdraw
	testing.SetOriginCaller(stranger)
	testing.SetRealm(testing.NewUserRealm(stranger))
	assertAbortsContains(t, "ERR_UNAUTHORIZED", func() {
		BotSwap(cross(cur), vid, "GNOT", "GNS", 100_000, 1, "stranger trade")
	})
	assertAbortsContains(t, "ERR_UNAUTHORIZED", func() {
		Withdraw(cross(cur), vid, "GNOT", 100_000)
	})

	// 9. Owner kills Bot Key -> Bot can no longer trade!
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	RevokeBotKey(cross(cur), vid, bot)

	testing.SetOriginCaller(bot)
	testing.SetRealm(testing.NewUserRealm(bot))
	assertAbortsContains(t, "ERR_REVOKED", func() {
		BotSwap(cross(cur), vid, "GNOT", "GNS", 100_000, 1, "post-revoke trade")
	})

	// 10. Owner withdraws both GNOT and GNS profits cleanly back to master wallet!
	testing.SetOriginCaller(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	ownerGnotBefore := wugnot.BalanceOf(owner)
	vaultGnotBefore := v.WugnotBalance
	Withdraw(cross(cur), vid, "GNOT", 2_000_000)
	Withdraw(cross(cur), vid, "GNS", 1_000_000)
	uassert.Equal(t, ownerGnotBefore+2_000_000, wugnot.BalanceOf(owner))
	uassert.Equal(t, int64(1_000_000), gns.BalanceOf(owner))
	uassert.Equal(t, vaultGnotBefore-2_000_000, v.WugnotBalance)
	uassert.Equal(t, int64(1_000_000), v.GnsBalance)

	// 11. JSON & Render smoke check
	j := GetVaultJSON(vid)
	uassert.True(t, strings.Contains(j, `"gnsBalance":1000000`))
	uassert.True(t, strings.Contains(Render("v/v1"), "My GnoSwap Bot Vault"))
}
