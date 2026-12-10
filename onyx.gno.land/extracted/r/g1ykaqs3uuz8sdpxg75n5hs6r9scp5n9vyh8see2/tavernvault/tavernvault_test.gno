package tavernvault

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// vaultAddr is this realm's on-chain address, used to fund the vault's bank
// balance in tests so Withdraw's SendCoins has backing funds.
func vaultAddr() address {
	return chain.PackageAddress("gno.land/r/g1ykaqs3uuz8sdpxg75n5hs6r9scp5n9vyh8see2/tavernvault")
}

func resetTestState() {
	// Only the deposit registry is reset between tests. totalAssets,
	// totalDeposited and totalWithdrawn are deliberately NOT reset: they
	// are cumulative accounting tied to the share ledger, which persists
	// across tests (init only runs once). Resetting them while supply was
	// outstanding would break the assets/supply invariant, so tests
	// assert deltas against snapshots instead.
	deposits = avl.Tree{}
	nextDepositID = 0
}

// depositAs simulates a user depositing amount ugnot with lockBlocks.
// It returns the deposit id and shares minted.
func depositAs(cur realm, user address, amount, lockBlocks int64) (int64, int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: amount}})
	return Deposit(cross(cur), lockBlocks)
}

// withdrawAs simulates user withdrawing shares from depositID.
func withdrawAs(cur realm, user address, depositID, shares int64) int64 {
	testing.SetRealm(testing.NewUserRealm(user))
	return Withdraw(cross(cur), depositID, shares)
}

// expectedShares prices a deposit against current state, mirroring
// sharesForDeposit.
func expectedShares(amount int64) int64 {
	supply := TotalSupply()
	assets := VaultAssets()
	if supply <= 0 || assets <= 0 {
		return amount
	}
	return amount * supply / assets
}

// expectedPayout prices a withdrawal against current state (no fee).
func expectedPayout(shares int64) int64 {
	return shares * VaultAssets() / TotalSupply()
}

func TestDepositMintsSharesAtCurrentPrice(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-dep")
	assets0 := VaultAssets()
	count0 := DepositCount()

	wantShares := expectedShares(1_000_000)
	id, shares := depositAs(cur, alice, 1_000_000, 0)
	uassert.Equal(t, count0+1, id)
	uassert.Equal(t, wantShares, shares)
	uassert.Equal(t, int64(1_000_000), BalanceOf(alice))
	uassert.Equal(t, assets0+1_000_000, VaultAssets())

	// Deposit record is stored.
	owner, amount, sh, redeemed, unlock, withdrawn := GetDeposit(id)
	uassert.Equal(t, alice, owner)
	uassert.Equal(t, int64(1_000_000), amount)
	uassert.Equal(t, shares, sh)
	uassert.Equal(t, int64(0), redeemed)
	uassert.Equal(t, int64(0), unlock)
	uassert.False(t, withdrawn)

	// A locked deposit records its unlock height.
	bob := testutils.TestAddress("bob-dep")
	height := runtime.ChainHeight()
	id2, _ := depositAs(cur, bob, 500_000, 100)
	_, _, _, _, unlock2, _ := GetDeposit(id2)
	uassert.Equal(t, height+100, unlock2)
}

func TestDepositRejectsBadCalls(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-rej")

	// No user realm set: the caller is a code realm, not an EOA.
	uassert.AbortsWithMessage(t, cur, "only direct user calls (maketx call) can deposit", func() {
		Deposit(cross(cur), 0)
	})

	// Empty send.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "deposit accepts only ugnot", func() {
		Deposit(cross(cur), 0)
	})

	// Wrong denom.
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "deposit accepts only ugnot", func() {
		Deposit(cross(cur), 0)
	})

	// Zero ugnot.
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 0}})
	uassert.AbortsWithMessage(t, cur, "deposit requires ugnot sent with the call (-send)", func() {
		Deposit(cross(cur), 0)
	})

	// Lock out of range.
	testing.SetOriginSend(chain.Coins{{Denom: Denom, Amount: 100}})
	uassert.AbortsWithMessage(t, cur, "lockBlocks out of range", func() {
		Deposit(cross(cur), -1)
	})
	uassert.AbortsWithMessage(t, cur, "lockBlocks out of range", func() {
		Deposit(cross(cur), MaxLockBlocks+1)
	})

	// Nothing was recorded.
	uassert.Equal(t, int64(0), DepositCount())
}

func TestWithdrawPaysFullAmountWhenUnlocked(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-wd")
	testing.IssueCoins(vaultAddr(), chain.Coins{{Denom, 100_000_000}})
	withdrawn0 := TotalWithdrawn()

	// Full withdraw of a fresh deposit returns exactly the deposit.
	id, shares := depositAs(cur, alice, 2_000_000, 0)
	payout := withdrawAs(cur, alice, id, shares)
	uassert.Equal(t, int64(2_000_000), payout)
	uassert.Equal(t, int64(0), BalanceOf(alice))
	_, _, _, redeemed, _, withdrawn := GetDeposit(id)
	uassert.Equal(t, shares, redeemed)
	uassert.True(t, withdrawn)
	uassert.Equal(t, withdrawn0+2_000_000, TotalWithdrawn())

	// Partial withdraw pays the pro-rata value at current price.
	id2, shares2 := depositAs(cur, alice, 1_000_000, 0)
	half := shares2 / 2
	want := expectedPayout(half)
	payout2 := withdrawAs(cur, alice, id2, half)
	uassert.Equal(t, want, payout2)
	uassert.Equal(t, shares2-half, BalanceOf(alice))
	_, _, _, redeemed2, _, withdrawn2 := GetDeposit(id2)
	uassert.Equal(t, half, redeemed2)
	uassert.False(t, withdrawn2)

	// Clean up: withdraw the rest so later tests start from a 1:1 price.
	withdrawAs(cur, alice, id2, shares2-half)
}

func TestWithdrawRejectsBadCalls(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-wrej")
	bob := testutils.TestAddress("bob-wrej")
	testing.IssueCoins(vaultAddr(), chain.Coins{{Denom, 100_000_000}})

	id, shares := depositAs(cur, alice, 1_000_000, 0)

	// Unknown deposit.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "unknown deposit id", func() {
		Withdraw(cross(cur), 9999, 1)
	})

	// Zero shares.
	uassert.AbortsWithMessage(t, cur, "shares must be > 0", func() {
		Withdraw(cross(cur), id, 0)
	})

	// More shares than the deposit holds.
	uassert.AbortsWithMessage(t, cur, "not enough shares in this deposit", func() {
		Withdraw(cross(cur), id, shares+1)
	})

	// Non-owner cannot withdraw.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "only the deposit owner can withdraw", func() {
		Withdraw(cross(cur), id, 1)
	})

	// Clean up.
	withdrawAs(cur, alice, id, shares)
}

func TestSharePriceRisesWithEarlyFee(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-price")
	bob := testutils.TestAddress("bob-price")
	testing.IssueCoins(vaultAddr(), chain.Coins{{Denom, 100_000_000}})

	// Both deposit 1,000,000 ugnot; price starts at 1:1.
	idA, sharesA := depositAs(cur, alice, 1_000_000, 0)
	uassert.Equal(t, PriceScale, SharePrice())
	idB, sharesB := depositAs(cur, bob, 1_000_000, 100) // locked

	// Bob withdraws early: 1% fee stays in the vault.
	wantB := expectedPayout(sharesB)
	feeB := wantB * EarlyWithdrawFeeBps / 10000
	payoutB := withdrawAs(cur, bob, idB, sharesB)
	uassert.Equal(t, wantB-feeB, payoutB)
	uassert.True(t, feeB > 0)

	// Share price rose by exactly the fee left behind.
	uassert.Equal(t, VaultAssets()*PriceScale/TotalSupply(), SharePrice())
	uassert.True(t, SharePrice() > PriceScale)

	// Alice withdraws: she gets more than she put in (fee accrual).
	wantA := expectedPayout(sharesA)
	payoutA := withdrawAs(cur, alice, idA, sharesA)
	uassert.Equal(t, wantA, payoutA)
	uassert.True(t, payoutA > 1_000_000)
}

func TestTimeLockFeeAndMaturity(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-lock")
	testing.IssueCoins(vaultAddr(), chain.Coins{{Denom, 100_000_000}})

	// Locked deposit of 1,000,000 ugnot.
	id, shares := depositAs(cur, alice, 1_000_000, 1000)
	_, _, _, _, unlock, _ := GetDeposit(id)
	uassert.True(t, unlock > runtime.ChainHeight())

	// Early: half out, 1% fee on the withdrawn half.
	half := shares / 2
	wantEarly := expectedPayout(half)
	feeEarly := wantEarly * EarlyWithdrawFeeBps / 10000
	payoutEarly := withdrawAs(cur, alice, id, half)
	uassert.Equal(t, wantEarly-feeEarly, payoutEarly)

	// Simulate maturity by moving the unlock height to the current height.
	d := mustGetDeposit(id)
	d.UnlockHeight = runtime.ChainHeight()
	deposits.Set(strconv.FormatInt(id, 10), d)

	// Matured: remaining shares out with no fee.
	rest := shares - half
	wantLate := expectedPayout(rest)
	payoutLate := withdrawAs(cur, alice, id, rest)
	uassert.Equal(t, wantLate, payoutLate)
	uassert.Equal(t, int64(0), BalanceOf(alice))
}

func TestGRC20TransferApproveTransferFrom(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-20")
	bob := testutils.TestAddress("bob-20")
	charlie := testutils.TestAddress("charlie-20")

	_, shares := depositAs(cur, alice, 1_000_000, 0)
	half := shares / 2

	// Transfer half to bob.
	testing.SetRealm(testing.NewUserRealm(alice))
	Transfer(cross(cur), bob, half)
	uassert.Equal(t, shares-half, BalanceOf(alice))
	uassert.Equal(t, half, BalanceOf(bob))

	// Alice approves bob to move 200,000; bob moves 150,000 to charlie.
	Approve(cross(cur), bob, 200_000)
	uassert.Equal(t, int64(200_000), Allowance(alice, bob))
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferFrom(cross(cur), alice, charlie, 150_000)
	uassert.Equal(t, shares-half-150_000, BalanceOf(alice))
	uassert.Equal(t, half, BalanceOf(bob))
	uassert.Equal(t, int64(150_000), BalanceOf(charlie))
	uassert.Equal(t, int64(50_000), Allowance(alice, bob))

	// Overspend is rejected.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "insufficient allowance", func() {
		TransferFrom(cross(cur), alice, charlie, 100_000)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "insufficient balance", func() {
		Transfer(cross(cur), bob, 1_000_000)
	})
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()

	alice := testutils.TestAddress("alice-render")
	testing.IssueCoins(vaultAddr(), chain.Coins{{Denom, 100_000_000}})

	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Vault"))
	uassert.True(t, strings.Contains(home, "TVLT"))
	uassert.True(t, strings.Contains(home, "Vault assets"))

	id, _ := depositAs(cur, alice, 1_000_000, 0)

	home2 := Render("")
	uassert.True(t, strings.Contains(home2, "1000000 ugnot"))
	uassert.True(t, strings.Contains(home2, "#1:"))

	userPage := Render("balance/" + alice.String())
	uassert.True(t, strings.Contains(userPage, alice.String()))
	uassert.True(t, strings.Contains(userPage, "1000000"))

	depPage := Render("deposit/" + strconv.FormatInt(id, 10))
	uassert.True(t, strings.Contains(depPage, "Deposit #1"))
	uassert.True(t, strings.Contains(depPage, "1000000 ugnot"))

	uassert.Equal(t, "404\n", Render("nonsense/path"))
	uassert.Equal(t, "404\n", Render("deposit/9999"))
	uassert.Equal(t, "404\n", Render("deposit/notanumber"))
}
