package streamcask

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const baseUnix int64 = 1_800_000_000

func resetRealmState() {
	nextID = 0
	streamsByID = avl.Tree{}
	senderIndex = avl.Tree{}
	recipientIndex = avl.Tree{}
	totalStreams = 0
	activeStreams = 0
	totalVolumeUgnot = 0
	totalWithdrawnUgnot = 0
	totalRefundedUgnot = 0
	vaultLiability = 0
}

func setTime(unixSec int64) {
	ctx := testing.GetContext()
	ctx.Time = time.Unix(unixSec, 0)
	testing.SetContext(ctx)
}

func creditDeposit(ugnot int64) {
	pkgAddr := chain.PackageAddress(realmPath)
	coins := chain.NewCoins(chain.NewCoin(Denom, ugnot))
	testing.IssueCoins(pkgAddr, coins)
	testing.SetOriginSend(coins)
}

func TestCreateAndLinearWithdrawFullLifecycle(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_linear")
	bob := testutils.TestAddress("bob_linear")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, 0, baseUnix+1000, 0, true, "Core Payroll")
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, uint64(1), TotalStreams())
	uassert.Equal(t, uint64(1), ActiveStreams())
	uassert.Equal(t, int64(1_000_000), VaultLiabilityUgnot())

	// At t=250s -> 250,000 ugnot vested; Bob withdraws partial 100,000.
	setTime(baseUnix + 250)
	uassert.Equal(t, int64(250_000), VestedOf(id))
	uassert.Equal(t, int64(250_000), WithdrawableOf(id))

	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(nil)
	got1 := Withdraw(cross(cur), id, 100_000)
	uassert.Equal(t, int64(100_000), got1)
	uassert.Equal(t, int64(150_000), WithdrawableOf(id))
	uassert.Equal(t, int64(900_000), VaultLiabilityUgnot())

	// At t=1000s (end) -> Bob calls Withdraw(id, 0) to sweep remaining 900,000.
	setTime(baseUnix + 1000)
	got2 := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(900_000), got2)
	uassert.Equal(t, int64(0), WithdrawableOf(id))
	uassert.Equal(t, int64(0), VaultLiabilityUgnot())
	uassert.Equal(t, uint64(0), ActiveStreams())

	// Verify Bob's actual on-chain coin balance equals exact deposit.
	bobBal := banker.NewReadonlyBanker().GetCoin(bob, Denom)
	uassert.Equal(t, int64(1_000_000), bobBal)
}

func TestCliffExactBoundaries(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_cliff")
	bob := testutils.TestAddress("bob_cliff")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix+300, baseUnix+1000, 0, true, "Cliff Grant")

	// t == start: locked.
	uassert.Equal(t, int64(0), WithdrawableOf(id))

	// t == cliff - 1: still locked, withdraw must abort.
	setTime(baseUnix + 299)
	uassert.Equal(t, int64(0), WithdrawableOf(id))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "StreamCask: nothing withdrawable yet", func() {
		Withdraw(cross(cur), id, 0)
	})

	// t == cliff: exact 30% unlocks immediately.
	setTime(baseUnix + 300)
	uassert.Equal(t, int64(300_000), WithdrawableOf(id))
	got := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(300_000), got)
}

func TestSteppedMilestoneVesting(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_step")
	bob := testutils.TestAddress("bob_step")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(4_000_000)
	// 4 equal steps over 400s -> 1,000,000 per 100s milestone.
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+400, 4, true, "Quarterly Grants")

	setTime(baseUnix + 99)
	uassert.Equal(t, int64(0), WithdrawableOf(id))

	setTime(baseUnix + 100)
	uassert.Equal(t, int64(1_000_000), WithdrawableOf(id))

	setTime(baseUnix + 299)
	uassert.Equal(t, int64(2_000_000), WithdrawableOf(id))

	testing.SetRealm(testing.NewUserRealm(bob))
	got := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(2_000_000), got)

	setTime(baseUnix + 400)
	gotFinal := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(2_000_000), gotFinal)
}

func TestCancelAtomicProratedZeroDust(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_cancel")
	bob := testutils.TestAddress("bob_cancel")

	// Prime deposit & duration to exercise floor rounding conservation.
	const deposit = int64(999_997)
	const dur = int64(997)

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(deposit)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+dur, 0, true, "Cancelable Stream")

	// Bob takes a small partial withdrawal at t = 200.
	setTime(baseUnix + 200)
	testing.SetRealm(testing.NewUserRealm(bob))
	w1 := Withdraw(cross(cur), id, 50_000)
	uassert.Equal(t, int64(50_000), w1)

	// Alice cancels at t = 613.
	setTime(baseUnix + 613)
	testing.SetRealm(testing.NewUserRealm(alice))
	payout, refund := Cancel(cross(cur), id)

	// Zero-dust conservation: w1 + payout + refund == deposit!
	uassert.Equal(t, deposit, w1+payout+refund)
	uassert.Equal(t, int64(0), VaultLiabilityUgnot())
	uassert.Equal(t, uint64(0), ActiveStreams())

	// Verify actual on-chain balances transferred to Alice and Bob.
	b := banker.NewReadonlyBanker()
	uassert.Equal(t, w1+payout, b.GetCoin(bob, Denom))
	uassert.Equal(t, refund, b.GetCoin(alice, Denom))
}

func TestCancelBeforeCliffRefundsFullDeposit(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_precliff")
	bob := testutils.TestAddress("bob_precliff")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(2_500_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix+500, baseUnix+1000, 0, true, "Pre-Cliff Cancel")

	setTime(baseUnix + 499)
	testing.SetRealm(testing.NewUserRealm(alice))
	payout, refund := Cancel(cross(cur), id)
	uassert.Equal(t, int64(0), payout)
	uassert.Equal(t, int64(2_500_000), refund)
	uassert.Equal(t, int64(0), banker.NewReadonlyBanker().GetCoin(bob, Denom))
	uassert.Equal(t, int64(2_500_000), banker.NewReadonlyBanker().GetCoin(alice, Denom))
}

func TestNonCancelableStreamRejectsCancel(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_noncancel")
	bob := testutils.TestAddress("bob_noncancel")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(500_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, false, "Irrevocable Lock")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "StreamCask: stream is non-cancelable", func() {
		Cancel(cross(cur), id)
	})
}

func TestDoubleCancelAndWithdrawAfterCancelRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_double")
	bob := testutils.TestAddress("bob_double")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Double Op Guard")

	setTime(baseUnix + 400)
	testing.SetRealm(testing.NewUserRealm(alice))
	Cancel(cross(cur), id)

	uassert.AbortsWithMessage(t, cur, "StreamCask: stream already canceled", func() {
		Cancel(cross(cur), id)
	})

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "StreamCask: stream is canceled", func() {
		Withdraw(cross(cur), id, 0)
	})
}

func TestUnauthorizedWithdrawCancelTopUpTransferRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_auth")
	bob := testutils.TestAddress("bob_auth")
	mallory := testutils.TestAddress("mallory_auth")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Auth Guard")

	setTime(baseUnix + 500)

	// Mallory cannot withdraw.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only recipient may withdraw", func() {
		Withdraw(cross(cur), id, 0)
	})

	// Alice (sender) cannot withdraw.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only recipient may withdraw", func() {
		Withdraw(cross(cur), id, 0)
	})

	// Bob (recipient) cannot cancel.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only sender may cancel", func() {
		Cancel(cross(cur), id)
	})

	// Mallory cannot cancel.
	testing.SetRealm(testing.NewUserRealm(mallory))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only sender may cancel", func() {
		Cancel(cross(cur), id)
	})

	// Mallory cannot top up (prevents sender refund theft vector).
	creditDeposit(100_000)
	uassert.AbortsWithMessage(t, cur, "StreamCask: only sender may top up", func() {
		TopUp(cross(cur), id)
	})

	// Alice cannot transfer Bob's recipient rights.
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only current recipient may transfer", func() {
		TransferRecipient(cross(cur), id, mallory)
	})
}

func TestAntiPhishingCodeRealmOriginSendRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_phish")
	bob := testutils.TestAddress("bob_phish")

	setTime(baseUnix)
	// Simulate an intermediary code realm calling CreateStream with an uncredited OriginSend.
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/evil/phisher"))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 1_000_000)))
	uassert.AbortsWithMessage(t, cur, "StreamCask: only direct user call (maketx call) accepted", func() {
		CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Phish Attempt")
	})

	// Direct EOA with phantom OriginSend (coins not credited to vault) is also caught by solvency guard.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin(Denom, 9_999_999_999)))
	uassert.AbortsWithMessage(t, cur, "StreamCask: vault solvency check failed (deposit not credited)", func() {
		CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Phantom Send")
	})
}

func TestInvalidDepositsAndParamsRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_invalid")
	bob := testutils.TestAddress("bob_invalid")

	setTime(baseUnix)

	// Zero send.
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(nil)
	uassert.AbortsWithMessage(t, cur, "StreamCask: must send strictly positive ugnot (single denom)", func() {
		CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Zero Send")
	})

	// Wrong denom.
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("uatom", 1000)))
	uassert.AbortsWithMessage(t, cur, "StreamCask: must send strictly positive ugnot (single denom)", func() {
		CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Wrong Denom")
	})

	// Self-stream rejected.
	creditDeposit(100_000)
	uassert.AbortsWithMessage(t, cur, "StreamCask: recipient cannot equal sender", func() {
		CreateStream(cross(cur), alice, baseUnix, baseUnix, baseUnix+1000, 0, true, "Self Stream")
	})

	// Vault realm as recipient rejected.
	uassert.AbortsWithMessage(t, cur, "StreamCask: recipient cannot be vault realm", func() {
		CreateStream(cross(cur), chain.PackageAddress(realmPath), baseUnix, baseUnix, baseUnix+1000, 0, true, "Vault Recipient")
	})

	// Title > 120 bytes rejected.
	longTitle := strings.Repeat("A", 121)
	uassert.AbortsWithMessage(t, cur, "StreamCask: title exceeds max length of 120 bytes", func() {
		CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, longTitle)
	})

	// Invalid schedule (end <= start) rejected.
	uassert.AbortsWithMessage(t, cur, "StreamCask: end time must be greater than start time", func() {
		CreateStream(cross(cur), bob, baseUnix+500, baseUnix+500, baseUnix+500, 0, true, "Bad Window")
	})
}

func TestTopUpAccountingAndSolvency(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_topup")
	bob := testutils.TestAddress("bob_topup")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "TopUp Stream")

	// At t=500, Bob claims 500,000.
	setTime(baseUnix + 500)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(500_000), Withdraw(cross(cur), id, 0))

	// At t=600, Alice tops up +1,000,000 (deposit becomes 2,000,000).
	setTime(baseUnix + 600)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	newDep := TopUp(cross(cur), id)
	uassert.Equal(t, int64(2_000_000), newDep)
	uassert.Equal(t, int64(2_000_000), TotalVolumeUgnot())
	uassert.Equal(t, int64(1_500_000), VaultLiabilityUgnot())

	// At t=600: vested = 60% of 2,000,000 = 1,200,000; withdrawn = 500,000 -> withdrawable = 700,000.
	uassert.Equal(t, int64(1_200_000), VestedOf(id))
	uassert.Equal(t, int64(700_000), WithdrawableOf(id))

	// After end, TopUp must be rejected.
	setTime(baseUnix + 1000)
	creditDeposit(500_000)
	uassert.AbortsWithMessage(t, cur, "StreamCask: cannot top up completed stream", func() {
		TopUp(cross(cur), id)
	})
}

func TestTransferRecipientAndSecondaryIndexUpdate(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_xfer")
	bob := testutils.TestAddress("bob_xfer")
	carol := testutils.TestAddress("carol_xfer")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Transferable Grant")

	// Bob is initially in recipientIndex; Carol is not.
	uassert.True(t, strings.Contains(ListByRecipientJSON(string(bob), 0, 10), `"id":1`))
	uassert.Equal(t, "[]", ListByRecipientJSON(string(carol), 0, 10))

	// Bob transfers stream to Carol at t=400.
	setTime(baseUnix + 400)
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferRecipient(cross(cur), id, carol)

	// Index atomically moved from Bob to Carol.
	uassert.Equal(t, "[]", ListByRecipientJSON(string(bob), 0, 10))
	uassert.True(t, strings.Contains(ListByRecipientJSON(string(carol), 0, 10), `"id":1`))

	// Old recipient Bob can no longer withdraw.
	uassert.AbortsWithMessage(t, cur, "StreamCask: only recipient may withdraw", func() {
		Withdraw(cross(cur), id, 0)
	})

	// New recipient Carol withdraws successfully.
	testing.SetRealm(testing.NewUserRealm(carol))
	got := Withdraw(cross(cur), id, 0)
	uassert.Equal(t, int64(400_000), got)
	uassert.Equal(t, int64(400_000), banker.NewReadonlyBanker().GetCoin(carol, Denom))
}

func TestWithdrawBoundsAndOverdrawRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_overdraw")
	bob := testutils.TestAddress("bob_overdraw")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Bounds Check")

	setTime(baseUnix + 200) // 200,000 available.
	testing.SetRealm(testing.NewUserRealm(bob))

	uassert.AbortsWithMessage(t, cur, "StreamCask: withdraw amount cannot be negative", func() {
		Withdraw(cross(cur), id, -1)
	})
	uassert.AbortsWithMessage(t, cur, "StreamCask: requested amount exceeds withdrawable balance", func() {
		Withdraw(cross(cur), id, 200_001)
	})
}

func TestJSONGettersAndPagination(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_json")
	bob := testutils.TestAddress("bob_json")
	carol := testutils.TestAddress("carol_json")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, `Grant "Alpha"`)
	creditDeposit(2_000_000)
	CreateStream(cross(cur), carol, baseUnix, baseUnix+200, baseUnix+1000, 4, false, "Grant Beta")

	// Single stream JSON contains escaped quotes & live fields.
	j1 := GetStreamJSON(1)
	uassert.True(t, strings.Contains(j1, `"title":"Grant \"Alpha\""`))
	uassert.True(t, strings.Contains(j1, `"scheduleKind":"Linear"`))

	// Newest-first pagination: offset=0 limit=1 returns stream #2.
	page0 := ListStreamsJSON(0, 1)
	uassert.True(t, strings.Contains(page0, `"id":2`))
	uassert.False(t, strings.Contains(page0, `"id":1`))

	// Sender index returns both streams for Alice.
	bySender := ListBySenderJSON(string(alice), 0, 10)
	uassert.True(t, strings.Contains(bySender, `"id":1`))
	uassert.True(t, strings.Contains(bySender, `"id":2`))

	// Stats JSON reports exact TVL and solvency.
	stats := GetStatsJSON()
	uassert.True(t, strings.Contains(stats, `"totalStreams":2`))
	uassert.True(t, strings.Contains(stats, `"vaultLiabilityUgnot":3000000`))
	uassert.True(t, strings.Contains(stats, `"solvent":true`))
}

func TestRenderAllRoutes(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_render")
	bob := testutils.TestAddress("bob_render")

	// Empty state home renders cleanly.
	emptyHome := Render("")
	uassert.True(t, strings.Contains(emptyHome, "StreamCask"))
	uassert.True(t, strings.Contains(emptyHome, "No streams created yet"))

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_500_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix+250, baseUnix+1000, 0, true, "Tavern Treasury")

	setTime(baseUnix + 500)

	// Home dashboard.
	home := Render("")
	uassert.True(t, strings.Contains(home, "Tavern Treasury"))
	uassert.True(t, strings.Contains(home, "1.500000 GNOT"))
	uassert.True(t, strings.Contains(home, "50.00%"))
	uassert.True(t, strings.Contains(home, "$help&func=CreateStream"))

	// Stream detail route with txlink actions & sparkline.
	detail := Render("stream/1")
	uassert.True(t, strings.Contains(detail, "Stream #1 — Tavern Treasury"))
	uassert.True(t, strings.Contains(detail, "Vesting Curve"))
	uassert.True(t, strings.Contains(detail, "$help&func=Withdraw"))
	uassert.True(t, strings.Contains(detail, "$help&func=Cancel"))
	uassert.True(t, strings.Contains(detail, "$help&func=TopUp"))

	// Address portfolio routes.
	bobView := Render("address/" + string(bob))
	uassert.True(t, strings.Contains(bobView, "Incoming Streams"))
	uassert.True(t, strings.Contains(bobView, "Tavern Treasury"))
	uassert.True(t, strings.Contains(bobView, "0.750000 GNOT"))

	aliceView := Render("address/" + string(alice))
	uassert.True(t, strings.Contains(aliceView, "Outgoing Streams"))
	uassert.True(t, strings.Contains(aliceView, "Tavern Treasury"))

	// JSON route.
	jsonView := Render("json")
	uassert.True(t, strings.Contains(jsonView, `"stats":`))
	uassert.True(t, strings.Contains(jsonView, `"streams":[`))

	// 404 routes.
	uassert.True(t, strings.Contains(Render("stream/999"), "404"))
	uassert.True(t, strings.Contains(Render("unknown/path"), "404"))
	_ = id
}

func TestCancelAfterFullVestingSettles100PercentToRecipient(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_postend")
	bob := testutils.TestAddress("bob_postend")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(800_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Post-End Cancel")

	// Even if Alice cancels after EndTime before Bob withdrew, 100% goes to Bob, 0 to Alice.
	setTime(baseUnix + 1500)
	testing.SetRealm(testing.NewUserRealm(alice))
	payout, refund := Cancel(cross(cur), id)
	uassert.Equal(t, int64(800_000), payout)
	uassert.Equal(t, int64(0), refund)
	uassert.Equal(t, int64(800_000), banker.NewReadonlyBanker().GetCoin(bob, Denom))
	uassert.Equal(t, int64(0), banker.NewReadonlyBanker().GetCoin(alice, Denom))
}

func TestMissingStreamPanicsCleanly(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_missing")
	testing.SetRealm(testing.NewUserRealm(alice))

	uassert.AbortsWithMessage(t, cur, "StreamCask: stream not found", func() {
		Withdraw(cross(cur), 42, 0)
	})
	uassert.AbortsWithMessage(t, cur, "StreamCask: stream not found", func() {
		Cancel(cross(cur), 0)
	})
	uassert.PanicsWithMessage(t, cur, "StreamCask: stream not found", func() {
		GetStreamJSON(999)
	})
}

func TestMultiStreamConcurrentAccountingInvariant(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_multi")
	bob := testutils.TestAddress("bob_multi")
	carol := testutils.TestAddress("carol_multi")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id1 := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Stream 1")
	creditDeposit(3_000_000)
	id2 := CreateStream(cross(cur), carol, baseUnix, baseUnix+500, baseUnix+1000, 2, false, "Stream 2")

	uassert.Equal(t, int64(4_000_000), VaultLiabilityUgnot())
	uassert.Equal(t, uint64(2), ActiveStreams())

	// At t=500: Bob withdraws 500k on id1, Carol withdraws 1.5M on id2.
	setTime(baseUnix + 500)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(500_000), Withdraw(cross(cur), id1, 0))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, int64(1_500_000), Withdraw(cross(cur), id2, 0))
	uassert.Equal(t, int64(2_000_000), VaultLiabilityUgnot())

	// Alice cancels id1 at t=700 (Bob gets +200k, Alice refunded 300k). Vault liability drops by 500k -> 1.5M.
	setTime(baseUnix + 700)
	testing.SetRealm(testing.NewUserRealm(alice))
	p, r := Cancel(cross(cur), id1)
	uassert.Equal(t, int64(200_000), p)
	uassert.Equal(t, int64(300_000), r)
	uassert.Equal(t, int64(1_500_000), VaultLiabilityUgnot())
	uassert.Equal(t, uint64(1), ActiveStreams())

	// At t=1000, Carol withdraws remaining 1.5M; total liability returns cleanly to 0.
	setTime(baseUnix + 1000)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, int64(1_500_000), Withdraw(cross(cur), id2, 0))
	uassert.Equal(t, int64(0), VaultLiabilityUgnot())
	uassert.Equal(t, uint64(0), ActiveStreams())
}

func TestTransferRecipientInvalidTargetsRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_xfer_bad")
	bob := testutils.TestAddress("bob_xfer_bad")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(500_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "Transfer Validation")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "StreamCask: new recipient equals current recipient", func() {
		TransferRecipient(cross(cur), id, bob)
	})
	uassert.AbortsWithMessage(t, cur, "StreamCask: new recipient cannot equal sender", func() {
		TransferRecipient(cross(cur), id, alice)
	})
	uassert.AbortsWithMessage(t, cur, "StreamCask: new recipient cannot be vault realm", func() {
		TransferRecipient(cross(cur), id, chain.PackageAddress(realmPath))
	})
}

func TestTopUpOnCanceledStreamRejected(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_topup_cancel")
	bob := testutils.TestAddress("bob_topup_cancel")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(500_000)
	id := CreateStream(cross(cur), bob, baseUnix, baseUnix, baseUnix+1000, 0, true, "TopUp After Cancel")

	setTime(baseUnix + 200)
	Cancel(cross(cur), id)

	creditDeposit(100_000)
	uassert.AbortsWithMessage(t, cur, "StreamCask: cannot top up canceled stream", func() {
		TopUp(cross(cur), id)
	})
}

func TestFutureStartStreamStatusAndPreStartWithdraw(cur realm, t *testing.T) {
	defer resetRealmState()
	alice := testutils.TestAddress("alice_future")
	bob := testutils.TestAddress("bob_future")

	setTime(baseUnix)
	testing.SetRealm(testing.NewUserRealm(alice))
	creditDeposit(1_000_000)
	id := CreateStream(cross(cur), bob, baseUnix+500, baseUnix+500, baseUnix+1500, 0, true, "Scheduled Launch")

	uassert.True(t, strings.Contains(GetStreamJSON(id), `"status":"Pending"`))
	uassert.Equal(t, int64(0), VestedOf(id))

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "StreamCask: nothing withdrawable yet", func() {
		Withdraw(cross(cur), id, 0)
	})

	// Advance into active window -> transitions to Streaming.
	setTime(baseUnix + 1000)
	uassert.True(t, strings.Contains(GetStreamJSON(id), `"status":"Streaming"`))
	uassert.Equal(t, int64(500_000), WithdrawableOf(id))
}
