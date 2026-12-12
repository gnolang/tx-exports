// M2c tests: the GRC20 rail. Rows F2, F4, H7 and the token half of the
// withdrawal rules from docs/TEST-PLAN.md.
//
// Two tokens are registered once for the whole run, under the vault's own
// path, so the tests exercise the real gno.land/r/nt/grc20reg/v0 wrappers
// rather than a stand-in: deposits are genuine allowance pulls and payouts
// are genuine transfers out of the realm's balance.
package vault2

import (
	"testing"
	"time"

	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	tokensReady bool
	tokA, tokB   *grc20.Token
	ledA, ledB   *grc20.PrivateLedger
	keyA, keyB   string
)

// registerTokens mints two registered GRC20 tokens into this test run's
// world. Registration lives in grc20reg's own state, which survives
// resetState, so it happens exactly once.
func registerTokens(cur realm) {
	if tokensReady {
		return
	}
	testing.SetRealm(testing.NewCodeRealm(RealmPath))
	tokA, ledA = grc20.NewToken("Vault Token A", "VTA", 4, 0, cur)
	keyA = grc20reg.Register(cross(cur), tokA, "")
	tokB, ledB = grc20.NewToken("Vault Token B", "VTB", 4, 0, cur)
	keyB = grc20reg.Register(cross(cur), tokB, "")
	tokensReady = true
}

// giveAndApprove mints `amount` of tok to user and lets the vault draw it.
func giveAndApprove(cur realm, t *testing.T, ledger *grc20.PrivateLedger, user address, amount int64) {
	uassert.NoError(t, ledger.Mint(user, amount), "mint test tokens")
	// On chain a user does this with the token realm's own Approve.
	ledger.ImpersonateTeller(user).Approve(0, cur, pkgAddr, amount)
}

func TestTokenDepositsAreTrackedSeparatelyFromGnot(cur realm, t *testing.T) {
	defer resetState()
	registerTokens(cur)

	owner := testutils.TestAddress("towner1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	fundRealm(1000)

	giveAndApprove(cur, t, ledA, owner, 5000)
	giveAndApprove(cur, t, ledB, owner, 7000)

	// F2: two tokens and the native rail are three independent balances.
	depositAs(cur, owner, id, 1000)
	depositTokenAs(cur, owner, id, keyA, 5000)
	depositTokenAs(cur, owner, id, keyB, 7000)

	uassert.Equal(t, int64(1000), GnotBalance(id), "F2: GNOT untouched by token deposits")
	uassert.Equal(t, int64(5000), TokenBalance(id, keyA), "F2: token A tracked")
	uassert.Equal(t, int64(7000), TokenBalance(id, keyB), "F2: token B tracked")
	uassert.Equal(t, "ping", status(id), "F2: deposits do not change state")

	// The tracked pots match what the token ledger says the realm holds.
	uassert.Equal(t, int64(5000), tokA.BalanceOf(pkgAddr), "F2: pot matches the ledger")
}

func TestTokenDepositRefusesUnknownUnapprovedAndLate(cur realm, t *testing.T) {
	defer resetState()
	registerTokens(cur)

	owner := testutils.TestAddress("towner2")
	stranger := testutils.TestAddress("tstranger1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, testutils.TestAddress("their1"), 10000)

	// An unregistered key and a zero amount are refused before anything
	// else can happen.
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "unknown token", func() {
		DepositToken(cross(cur), id, "gno.land/r/nope.NOPE", 100)
	})
	uassert.AbortsWithMessage(t, cur, "amount must be positive", func() {
		DepositToken(cross(cur), id, keyA, 0)
	})

	// The owner holds tokens but has granted this vault no allowance: the
	// pull is refused and nothing is recorded.
	uassert.NoError(t, ledA.Mint(owner, 1000), "mint test tokens")
	uassert.AbortsWithMessage(t, cur, "insufficient allowance", func() {
		DepositToken(cross(cur), id, keyA, 1000)
	})
	uassert.Equal(t, int64(0), TokenBalance(id, keyA), "no partial booking without allowance")

	// An allowance belongs to whoever granted it: a stranger approving this
	// vault is no use to the owner calling it.
	giveAndApprove(cur, t, ledA, stranger, 1000)
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "insufficient allowance", func() {
		DepositToken(cross(cur), id, keyA, 1000)
	})
	uassert.Equal(t, int64(0), TokenBalance(id, keyA), "F2: still nothing booked")

	// The right allowance makes the very same call succeed.
	ledA.ImpersonateTeller(owner).Approve(0, cur, pkgAddr, 1000)
	depositTokenAs(cur, owner, id, keyA, 1000)
	uassert.Equal(t, int64(1000), TokenBalance(id, keyA), "allowance granted, deposit lands")

	// Once claimable the token rail closes for the same reason the GNOT
	// rail does: no mid-claim dilution.
	reachClaimable(id, owner)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")

	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "vault is not accepting deposits", func() {
		DepositToken(cross(cur), id, keyA, 1)
	})
	uassert.Equal(t, int64(1000), TokenBalance(id, keyA), "F6: pot unchanged")
}

func TestClaimPaysEachRailOutOfItsOwnPot(cur realm, t *testing.T) {
	defer resetState()
	registerTokens(cur)

	owner := testutils.TestAddress("towner3")
	h1 := testutils.TestAddress("their2")
	h2 := testutils.TestAddress("their3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, h1, 6000)
	AddHeir(cross(cur), id, h2, 4000)

	fundRealm(1000003)
	giveAndApprove(cur, t, ledA, owner, 777777)
	depositAs(cur, owner, id, 1000003)
	depositTokenAs(cur, owner, id, keyA, 777777)
	reachClaimable(id, owner)

	// h1 claims first; both rails must snapshot now and hold that base for
	// whoever comes second.
	g1gnot, g1tok := bal(h1), tokA.BalanceOf(h1)
	claimAs(cur, h1, id)

	uassert.Equal(t, int64(600001), bal(h1)-g1gnot, "F3: GNOT share of the GNOT balance")
	uassert.Equal(t, int64(466666), tokA.BalanceOf(h1)-g1tok, "F4: token share of the token pot")
	uassert.Equal(t, int64(311110), TokenClaimableShare(id, keyA, h2),
		"F4: base held for the second claim, not the shrunken balance")

	g2gnot, g2tok := bal(h2), tokA.BalanceOf(h2)
	claimAs(cur, h2, id)
	uassert.Equal(t, int64(400001), bal(h2)-g2gnot, "same GNOT base, order-independent")
	uassert.Equal(t, int64(311110), tokA.BalanceOf(h2)-g2tok, "same token base, order-independent")

	// Conservation on both rails, and each remainder stays in its own pot.
	uassert.Equal(t, int64(1000003), (bal(h1)-g1gnot)+(bal(h2)-g2gnot)+GnotBalance(id),
		"F3: GNOT claims + remainder == GNOT deposits")
	uassert.Equal(t, int64(777777),
		(tokA.BalanceOf(h1)-g1tok)+(tokA.BalanceOf(h2)-g2tok)+TokenBalance(id, keyA),
		"F4: token claims + remainder == token deposits")
	uassert.Equal(t, int64(1), GnotBalance(id), "F4: GNOT remainder is not spent on tokens")
	uassert.Equal(t, int64(1), TokenBalance(id, keyA), "F4: token remainder is not spent on GNOT")
	uassert.Equal(t, "closed", status(id), "every share claimed")
}

func TestTokenWithdrawalsFollowTheSameOwnerRules(cur realm, t *testing.T) {
	defer resetState()
	registerTokens(cur)

	owner := testutils.TestAddress("towner4")
	guardian := testutils.TestAddress("tguard1")
	heir := testutils.TestAddress("their4")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, guardian)
	AddHeir(cross(cur), id, heir, 10000)
	giveAndApprove(cur, t, ledA, owner, 10000)
	depositTokenAs(cur, owner, id, keyA, 10000)

	// Healthy: the owner takes what they put in.
	before := tokA.BalanceOf(owner)
	tokenWithdrawAs(cur, owner, id, keyA, 4000)
	uassert.Equal(t, int64(4000), tokA.BalanceOf(owner)-before, "O1: tokens actually moved")
	uassert.Equal(t, int64(6000), TokenBalance(id, keyA), "O1: pot tracked the payout")

	// A guardian holds no purse, in either rail. And an unregistered key is
	// refused while the vault is still healthy, so the message is about the
	// token rather than the clock.
	testing.SetRealm(testing.NewUserRealm(guardian))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		WithdrawToken(cross(cur), id, keyA, 6000)
	})
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "unknown token", func() {
		WithdrawToken(cross(cur), id, "gno.land/r/nope.NOPE", 1)
	})
	uassert.AbortsWithMessage(t, cur, "insufficient vault balance", func() {
		WithdrawToken(cross(cur), id, keyA, 6001)
	})

	// Once claimable the owner is locked out of the token pot too.
	advance(DefaultCheckIn + DefaultAging + DefaultGrace + time.Second)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "only a healthy vault can withdraw", func() {
		WithdrawToken(cross(cur), id, keyA, 1)
	})
	uassert.Equal(t, int64(6000), TokenBalance(id, keyA), "O2: pot untouched")
}

func TestCancelReturnsTheWholeVaultIncludingTokens(cur realm, t *testing.T) {
	defer resetState()
	registerTokens(cur)

	owner := testutils.TestAddress("towner5")
	heir := testutils.TestAddress("their5")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(5000)
	giveAndApprove(cur, t, ledA, owner, 3000)
	depositAs(cur, owner, id, 5000)
	depositTokenAs(cur, owner, id, keyA, 3000)

	gnotBefore, tokBefore := bal(owner), tokA.BalanceOf(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Cancel(cross(cur), id)

	uassert.Equal(t, "cancelled", status(id), "L10: cancelled")
	uassert.Equal(t, int64(5000), bal(owner)-gnotBefore, "L10: GNOT refunded")
	uassert.Equal(t, int64(3000), tokA.BalanceOf(owner)-tokBefore, "L10: tokens refunded")
	uassert.Equal(t, int64(0), GnotBalance(id), "vault empty")
	uassert.Equal(t, int64(0), TokenBalance(id, keyA), "pot empty")
}

// --- helpers local to the token rail ---

func depositTokenAs(cur realm, user address, id int, tokenKey string, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	DepositToken(cross(cur), id, tokenKey, amount)
}

func tokenWithdrawAs(cur realm, user address, id int, tokenKey string, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	WithdrawToken(cross(cur), id, tokenKey, amount)
}
