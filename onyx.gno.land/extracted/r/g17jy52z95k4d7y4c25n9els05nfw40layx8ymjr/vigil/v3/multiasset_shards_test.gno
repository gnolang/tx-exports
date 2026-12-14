package vigil

import (
	"bytes"
	"strings"
	"testing"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/uassert/v0"

	"gno.land/p/g17jy52z95k4d7y4c25n9els05nfw40layx8ymjr/vigil/shamir"
)

// evilTeller embeds a canonical grc20.Teller to attempt the Gno v1.8.1
// capability-spoofing embedding attack. Must be rejected by grc20.IsCanonicalTeller.
type evilTeller struct {
	grc20.Teller
}

func TestMultiAssetGRC20DepositSettleZeroDustAndCloseRefund(cur realm, t *testing.T) {
	resetState()
	setTime(1_880_000_000)

	// Mint a real p/nt/grc20/v0 token ("USDG", 6 decimals) to Alice
	tok, ledger := grc20.NewToken("Gno USD", "USDG", 6, 1, cur)
	uassert.NoError(t, ledger.Mint(alice, 50_000_000))

	// Vault #1: Odd 10,000,001 ugnot + Odd 10,000,001 USDG split across 3 heirs (3334/3333/3333) + 1% keeper
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 10_000_001)
	spec := bob.String() + ":3334," + carol.String() + ":3333," + dave.String() + ":3333"
	id := CreateVault(cross(cur), spec, guardian, 300, 300, 100, "Multi-Asset USDG + GNOT Vault", "")

	// Alice approves Vigil realm to pull 10,000,001 USDG, then calls DepositGRC20
	uassert.NoError(t, ledger.Approve(alice, realmAddr, 10_000_001))
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	DepositGRC20(cross(cur), id, tok, 10_000_001)
	uassert.Equal(t, int64(10_000_001), VaultTokenBalance(id, "USDG"))
	uassert.Equal(t, int64(10_000_001), tok.BalanceOf(realmAddr))

	// Render & JSON expose the locked GRC20 holding
	uassert.True(t, strings.Contains(Render("v/1"), "USDG"))
	uassert.True(t, strings.Contains(GetVaultJSON(id), `"symbol":"USDG"`))

	// Expire and Execute: verify BOTH ugnot AND USDG settle with ZERO dust
	setTime(1_880_000_300)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	bobG0, carolG0, daveG0, keepG0 := balance(bob), balance(carol), balance(dave), balance(keeper)
	setTime(1_880_000_600)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)

	// Native ugnot zero-dust check
	gSum := (balance(keeper) - keepG0) + (balance(bob) - bobG0) + (balance(carol) - carolG0) + (balance(dave) - daveG0)
	uassert.Equal(t, int64(10_000_001), gSum)

	// GRC20 USDG zero-dust check (keeper=100,000; bob=3,300,661; carol=3,299,670; dave=3,299,670)
	uassert.Equal(t, int64(100_000), tok.BalanceOf(keeper))
	uassert.Equal(t, int64(3_300_661), tok.BalanceOf(bob))
	uassert.Equal(t, int64(3_299_670), tok.BalanceOf(carol))
	uassert.Equal(t, int64(3_299_670), tok.BalanceOf(dave))
	uassert.Equal(t, int64(0), tok.BalanceOf(realmAddr))

	// Vault #2: WithdrawAndClose refunds 100% of BOTH ugnot AND GRC20 to owner
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 2_000_000)
	id2 := CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Closable Multi-Asset", "")
	aliceTokBefore := tok.BalanceOf(alice)
	uassert.NoError(t, ledger.Approve(alice, realmAddr, 5_000_000))
	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	DepositGRC20(cross(cur), id2, tok, 5_000_000)
	uassert.Equal(t, aliceTokBefore-5_000_000, tok.BalanceOf(alice))

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	WithdrawAndClose(cross(cur), id2)
	uassert.Equal(t, aliceTokBefore, tok.BalanceOf(alice))
	uassert.Equal(t, int64(0), tok.BalanceOf(realmAddr))
}

func TestNonCanonicalGRC20TellerRejected(cur realm, t *testing.T) {
	resetState()
	setTime(1_885_000_000)

	tok, _ := grc20.NewToken("Shield Token", "SHLD", 6, 2, cur)
	wrapped := &evilTeller{Teller: tok.ReadonlyTeller()}

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 1_000_000)
	id := CreateVault(cross(cur), bob.String()+":10000", "", 300, 300, 0, "Security Test Vault", "")

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 0)
	uassert.AbortsContains(t, cur, "non-canonical GRC20 teller rejected", func() {
		DepositGRC20Teller(cross(cur), id, wrapped, 1_000)
	})
}

func TestPerHeirShamirShardsSetCombineAndIndividualPurgeRefund(cur realm, t *testing.T) {
	resetState()
	setTime(1_890_000_000)

	testing.SetRealm(testing.NewUserRealm(alice))
	attachCoins(alice, 3_000_000)
	spec := bob.String() + ":4000," + carol.String() + ":3500," + dave.String() + ":2500"
	id := CreateVault(cross(cur), spec, "", 300, 300, 100, "2-of-3 Shamir Threshold Vault", "")

	// Split real master secret into 2-of-3 GF(256) Shamir shares using pure-Gno p/vigil/shamir
	secret := []byte("Hardware wallet in Zurich safe #42 — 2-of-3 quorum required")
	seed := []byte("vigil-threshold-recovery-seed-32bytes-exact!!")
	splitShares, err := shamir.Split(secret, 2, 3, seed)
	uassert.NoError(t, err)

	// Owner stores 1 shard per heir on-chain
	heirs := []address{bob, carol, dave}
	for i, h := range heirs {
		testing.SetRealm(testing.NewUserRealm(alice))
		attachCoins(alice, 0)
		SetHeirShard(cross(cur), id, 2, h, shamir.EncodeShare(splitShares[i]))
	}
	uassert.True(t, strings.Contains(Render("v/1"), "2-of-3 Quorum"))

	// Cannot purge before settlement
	testing.SetRealm(testing.NewUserRealm(bob))
	attachCoins(bob, 0)
	uassert.AbortsContains(t, cur, "after vault settlement", func() {
		PurgeShard(cross(cur), id)
	})

	// Settle vault
	setTime(1_890_000_300)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	TriggerGrace(cross(cur), id)

	setTime(1_890_000_600)
	testing.SetRealm(testing.NewUserRealm(keeper))
	attachCoins(keeper, 0)
	Execute(cross(cur), id)

	// Bob & Dave (2 of 3 heirs) fetch their on-chain shards and reconstruct the EXACT secret
	sBob, err := shamir.DecodeShare(GetHeirShard(id, bob))
	uassert.NoError(t, err)
	sDave, err := shamir.DecodeShare(GetHeirShard(id, dave))
	uassert.NoError(t, err)
	recovered, err := shamir.Combine([]shamir.Share{sBob, sDave})
	uassert.NoError(t, err)
	uassert.True(t, bytes.Equal(secret, recovered))

	// Bob purges ONLY his own shard -> Carol & Dave's shards stay intact!
	testing.SetRealm(testing.NewUserRealm(bob))
	attachCoins(bob, 0)
	PurgeShard(cross(cur), id)
	uassert.Equal(t, "", GetHeirShard(id, bob))
	uassert.True(t, GetHeirShard(id, carol) != "")
	uassert.True(t, GetHeirShard(id, dave) != "")

	// Dave purges his own shard independently
	testing.SetRealm(testing.NewUserRealm(dave))
	attachCoins(dave, 0)
	PurgeShard(cross(cur), id)
	uassert.Equal(t, "", GetHeirShard(id, dave))
	uassert.Equal(t, uint64(2), totalShardsPurged)
}
