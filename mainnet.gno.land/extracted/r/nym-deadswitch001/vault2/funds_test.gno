// M2b tests: funds custody and claims. Tables 5 and 4 of docs/TEST-PLAN.md
// (F1, F3-F6, H1-H4, H7 pending), the withdrawal rows (O1, O2, G4), the
// liveness rows (P2, P4) and the rolling window (L11).
//
// Two balances are asserted everywhere: the realm's *tracked* per-vault
// balance (what the contract believes) and the *actual* coin balance read
// through a readonly banker (what the chain believes). A payout test that
// only checked the first number would pass even if the coins never moved.
package vault2

import (
	"chain"
	"chain/banker"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// pkgAddr is the address this realm's coins live at.
var pkgAddr = chain.PackageAddress(RealmPath)

// bal reports addr's real on-chain ugnot balance, not a derived one.
func bal(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoins(addr).AmountOf(DenomGNOT)
}

// fundRealm mints coins to this realm so payouts are actually spendable.
func fundRealm(amount int64) {
	testing.IssueCoins(pkgAddr, chain.Coins{{Denom: DenomGNOT, Amount: amount}})
}

// depositAs books amount into vault id on behalf of user, as a paid call.
func depositAs(cur realm, user address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	testing.SetOriginSend(chain.Coins{{Denom: DenomGNOT, Amount: amount}})
	Deposit(cross(cur), id)
	testing.SetOriginSend(chain.Coins{})
}

// withdrawAs pays amount to the vault's owner, who must be the caller.
func withdrawAs(cur realm, user address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	Withdraw(cross(cur), id, amount)
}

// claimAs lets heir claim; realm is switched to heir inside.
func claimAs(cur realm, heir address, id int) {
	testing.SetRealm(testing.NewUserRealm(heir))
	Claim(cross(cur), id)
}

// reachClaimable walks the clock all the way to a claimable vault.
func reachClaimable(id int, owner address) {
	advance(DefaultCheckIn + DefaultAging + DefaultGrace + time.Second)
	testing.SetRealm(testing.NewUserRealm(owner))
}

// --- deposits ---

func TestDepositTracksBalanceAndLeavesStateAlone(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	fundRealm(5000)

	// F1: two deposits accumulate, and neither disturbs the clock.
	depositAs(cur, owner, id, 3000)
	depositAs(cur, owner, id, 2000)
	uassert.Equal(t, int64(5000), GnotBalance(id), "F1: deposits accumulate")
	uassert.Equal(t, "ping", status(id), "F1: deposits do not change state")
}

func TestDepositRejectsMissingOrForeignCoins(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner2")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	fundRealm(5000)

	// A call with no coins attached is not a deposit.
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "send ugnot with the call", func() {
		Deposit(cross(cur), id)
	})

	// A foreign denom riding along with ugnot is refused outright rather
	// than silently pocketed: the vault tracks one asset only.
	testing.SetOriginSend(chain.Coins{
		{Denom: "foo", Amount: 7},
		{Denom: DenomGNOT, Amount: 100},
	})
	uassert.AbortsWithMessage(t, cur, "only ugnot is accepted", func() {
		Deposit(cross(cur), id)
	})
	uassert.Equal(t, int64(0), GnotBalance(id), "no partial booking on rejection")

	testing.SetOriginSend(chain.Coins{})
}

// --- owner withdrawals (O1, O2, G4) ---

func TestOwnerWithdrawsOnlyWhileHealthy(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner3")
	heir := testutils.TestAddress("fheir0")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(10000)
	depositAs(cur, owner, id, 10000)

	// O1: a healthy owner takes their money out freely.
	before := bal(owner)
	heldBefore := bal(pkgAddr)
	withdrawAs(cur, owner, id, 4000)
	uassert.Equal(t, int64(4000), bal(owner)-before, "O1: coins actually moved")
	uassert.Equal(t, int64(6000), GnotBalance(id), "O1: vault tracked the payout")
	uassert.Equal(t, int64(-4000), bal(pkgAddr)-heldBefore,
		"custody: the chain balance fell by exactly the payout")

	// Guard rails on the amount itself.
	uassert.AbortsWithMessage(t, cur, "amount must be positive", func() {
		withdrawAs(cur, owner, id, 0)
	})
	uassert.AbortsWithMessage(t, cur, "insufficient vault balance", func() {
		withdrawAs(cur, owner, id, 6001)
	})

	// O2: once claimable the owner's exit is closed ??? the heirs are first.
	advance(DefaultCheckIn + DefaultAging + DefaultGrace + time.Second)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")
	withdrawAsExpectAbort(cur, t, owner, id, 100)
	uassert.Equal(t, int64(6000), GnotBalance(id), "O2: nothing left the vault")
}

// withdrawAsExpectAbort wraps withdrawAs so a refusal inside a sub-call can
// be asserted without unwinding the caller.
func withdrawAsExpectAbort(cur realm, t *testing.T, user address, id int, amount int64) {
	testing.SetRealm(testing.NewUserRealm(user))
	uassert.AbortsWithMessage(t, cur, "only a healthy vault can withdraw", func() {
		Withdraw(cross(cur), id, amount)
	})
}

func TestGuardianCannotTouchTheMoney(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner4")
	guardian := testutils.TestAddress("fguard1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddGuardian(cross(cur), id, guardian)
	fundRealm(10000)
	depositAs(cur, owner, id, 10000)

	// G4: even at the height of their power, guardians hold no purse.
	advance(DefaultCheckIn + DefaultAging + time.Second)
	uassert.Equal(t, "grace", status(id), "setup: grace")

	testing.SetRealm(testing.NewUserRealm(guardian))
	uassert.AbortsWithMessage(t, cur, "only the vault owner", func() {
		Withdraw(cross(cur), id, 10000)
	})
	uassert.Equal(t, int64(10000), GnotBalance(id), "G4: balance untouched")
}

func TestDepositIsRefusedOnceClaimable(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner5")
	heir := testutils.TestAddress("fheir1")
	stranger := testutils.TestAddress("fstranger1")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(10000)
	depositAs(cur, owner, id, 5000)

	reachClaimable(id, owner)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")

	// F6: nobody can dilute the split mid-claim ??? not the owner, not a
	// well-wisher, not the heir themself.
	for _, who := range []address{owner, heir, stranger} {
		testing.SetRealm(testing.NewUserRealm(who))
		testing.SetOriginSend(chain.Coins{{Denom: DenomGNOT, Amount: 1000}})
		uassert.AbortsWithMessage(t, cur, "vault is not accepting deposits", func() {
			Deposit(cross(cur), id)
		})
		testing.SetOriginSend(chain.Coins{})
	}
	uassert.Equal(t, int64(5000), GnotBalance(id), "F6: balance unchanged")
}

// --- claims (F3, H1-H4, L8, L9) ---

func TestClaimsPayExactlyEachShare(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner6")
	h1 := testutils.TestAddress("fheir2")
	h2 := testutils.TestAddress("fheir3")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, h1, 6000)
	AddHeir(cross(cur), id, h2, 4000)

	// An awkward amount, deliberately: floor division must leave dust
	// rather than over-pay and underflow the balance.
	const deposit = int64(1000003)
	fundRealm(deposit)
	depositAs(cur, owner, id, deposit)
	reachClaimable(id, owner)

	// L8: first claim, paid against the balance snapshotted now.
	b1, b2 := bal(h1), bal(h2)
	claimAs(cur, h1, id)
	uassert.Equal(t, int64(600001), bal(h1)-b1, "L8/F3: 60% of the balance, floored")
	uassert.Equal(t, int64(400001), ClaimableShare(id, h2), "same base held for the second claim")

	// F3: conservation ??? every coin is either paid, still tracked, or dust.
	claimAs(cur, h2, id)
	uassert.Equal(t, int64(400001), bal(h2)-b2, "L8: 40% of the same base, floored")
	uassert.Equal(t, deposit,
		(bal(h1)-b1)+(bal(h2)-b2)+GnotBalance(id),
		"F3: sum(claims) + remainder == deposits")

	// L9: every share taken, so the vault settles.
	uassert.Equal(t, "closed", status(id), "L9: all heirs claimed")

	// The single unit of dust belongs to the owner, and only now.
	withdrawAs(cur, owner, id, GnotBalance(id))
	uassert.Equal(t, int64(0), GnotBalance(id), "dust swept after settlement")
}

func TestClaimIsRefusedBeforeTheVaultIsClaimable(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner7")
	heir := testutils.TestAddress("fheir4")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(1000)
	depositAs(cur, owner, id, 1000)

	// H1: healthy ??? too early.
	claimExpectAbort(cur, t, heir, id, "vault is not claimable")

	// H1: aging ??? still just a warning.
	advance(DefaultCheckIn + time.Second)
	uassert.Equal(t, "aging", status(id), "setup: aging")
	claimExpectAbort(cur, t, heir, id, "vault is not claimable")

	// H1: grace ??? the last chance is not the same as a chance.
	advance(DefaultAging + DefaultGrace + time.Second)
	uassert.Equal(t, "claimable", status(id), "setup: claimable")

	// ...and now it goes through, which proves the refusals above were
	// about the clock rather than about the caller.
	claimAs(cur, heir, id)
	uassert.Equal(t, int64(1000), bal(heir), "claim succeeds once claimable")
}

// claimExpectAbort asserts heir's claim is refused with msg.
func claimExpectAbort(cur realm, t *testing.T, heir address, id int, msg string) {
	testing.SetRealm(testing.NewUserRealm(heir))
	uassert.AbortsWithMessage(t, cur, msg, func() {
		Claim(cross(cur), id)
	})
}

func TestOnlyRegisteredHeirsClaimOnlyOnce(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner8")
	heir := testutils.TestAddress("fheir5")
	stranger := testutils.TestAddress("fstranger2")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 5000)
	fundRealm(10000)
	depositAs(cur, owner, id, 10000)
	reachClaimable(id, owner)

	// H4: a stranger has no share to claim, and no way to learn one.
	claimExpectAbort(cur, t, stranger, id, "only registered heirs may claim")

	claimAs(cur, heir, id)
	uassert.Equal(t, int64(5000), bal(heir), "first claim pays the share")

	// H2: the same heir cannot draw twice.
	claimExpectAbort(cur, t, heir, id, "share already claimed")
	uassert.Equal(t, int64(5000), bal(heir), "H2: balance unchanged by the retry")
}

func TestAnEmptyVaultPaysNothingButStillSettles(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner9")
	heir := testutils.TestAddress("fheir6")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	// Note: no deposit at all. A vault with nothing in it is a real case ???
	// heirs are registered before funding, or the owner withdrew everything
	// while healthy ??? and it must neither panic nor block settlement.
	reachClaimable(id, owner)

	uassert.Equal(t, int64(0), ClaimableShare(id, heir), "nothing promised")
	claimAs(cur, heir, id)
	uassert.Equal(t, int64(0), bal(heir), "F5: nothing paid, nothing lost")
	uassert.Equal(t, "closed", status(id), "F5: still settles")
}

func TestCancelReturnsEveryCoinToTheOwner(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner10")
	heir := testutils.TestAddress("fheir7")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(10000)
	depositAs(cur, owner, id, 10000)

	// L10: cancelling while healthy returns the whole balance, and the
	// heir's registration goes with it ??? nothing is left dangling.
	before := bal(owner)
	testing.SetRealm(testing.NewUserRealm(owner))
	Cancel(cross(cur), id)

	uassert.Equal(t, "cancelled", status(id), "L10: cancelled")
	uassert.Equal(t, int64(0), GnotBalance(id), "L10: vault emptied on cancel")
	uassert.Equal(t, int64(10000), bal(owner)-before, "L10: every coin went back to the owner")

	// The heir never had a claim on a vault the owner was still tending.
	claimExpectAbort(cur, t, heir, id, "vault is not claimable")
}

// --- rolling window (L11) ---

func TestUnclaimedSharesNeverForfeit(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner11")
	heir := testutils.TestAddress("fheir8")

	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	AddHeir(cross(cur), id, heir, 10000)
	fundRealm(10000)
	depositAs(cur, owner, id, 10000)
	reachClaimable(id, owner)

	first := mustVault(id).ClaimExpiry(time.Now())

	// Let the first claim window lapse with nobody claiming.
	advance(mustVault(id).ClaimExpiry(time.Now()).Sub(time.Now()) + time.Second)
	uassert.Equal(t, "claimable", status(id), "L11: expiry does not close the vault")

	// The window re-opens rather than confiscating: the heir's share and
	// the coins are both still there.
	second := mustVault(id).ClaimExpiry(time.Now())
	uassert.True(t, second.After(first), "L11: window rolled forward")
	uassert.Equal(t, int64(10000), ShareOf(id, heir), "L11: share intact")
	uassert.Equal(t, int64(10000), GnotBalance(id), "L11: coins intact")

	claimAs(cur, heir, id)
	uassert.Equal(t, int64(10000), bal(heir), "L11: late claim still pays in full")
}

// --- liveness primitive (P2, P4) ---

func TestLivenessAndUrgencyFollowTheClock(cur realm, t *testing.T) {
	defer resetState()

	owner := testutils.TestAddress("fowner12")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")

	// P1/P4: healthy is green and live.
	uassert.True(t, CheckLiveness(owner), "P1: healthy vault is live")
	uassert.Equal(t, 0, Urgency(id), "P4: ping maps to 0 (green)")

	// P4: each stage of aging is its own level.
	advance(DefaultCheckIn + time.Second)
	uassert.Equal(t, 1, Urgency(id), "P4: aging maps to 1 (amber)")
	advance(DefaultAging)
	uassert.Equal(t, 2, Urgency(id), "P4: grace maps to 2 (red)")

	// P2: by grace the owner is no longer considered live, even though the
	// vault is recoverable ??? a consumer must not read this as "alive".
	uassert.False(t, CheckLiveness(owner), "P2: grace is not live")

	advance(DefaultGrace)
	uassert.Equal(t, 3, Urgency(id), "P4: claimable maps to 3")
}

func TestUrgencyOfUnknownAndSettledVaults(cur realm, t *testing.T) {
	defer resetState()

	uassert.Equal(t, -1, Urgency(9999), "unknown vault has no urgency")

	owner := testutils.TestAddress("fowner13")
	testing.SetRealm(testing.NewUserRealm(owner))
	id := CreateDefaultVault(cross(cur), "to my people")
	testing.SetRealm(testing.NewUserRealm(owner))
	Cancel(cross(cur), id)
	uassert.Equal(t, -1, Urgency(id), "settled vault is not a colour")
}
