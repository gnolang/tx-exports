package hourglass

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func resetVault() {
	nextID = seqid.ID(0)
	streams = avl.NewTree()
	bySender = avl.NewTree()
	byRecipient = avl.NewTree()
	totalDeposited = 0
	totalWithdrawn = 0
	totalRefunded = 0
	activeCount = 0
	totalStreams = 0
}

// fundAndCreate simulates a direct EOA maketx call with -send ugnot, crediting
// the vault balance just as the chain bank keeper does before invoking the realm.
func fundAndCreate(
	cur realm,
	sender address,
	recipient address,
	amount int64,
	startOffset int64,
	cliffOffset int64,
	duration int64,
	shape string,
	steps int64,
	cancelable bool,
	label string,
) uint64 {
	if amount > 0 {
		testing.IssueCoins(realmAddr, chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
	}
	testing.SetRealm(testing.NewUserRealm(sender))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: amount}})
	return CreateStream(cross(cur), recipient, startOffset, cliffOffset, duration, shape, steps, cancelable, label)
}

func advanceSeconds(sec int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(sec) * time.Second)
	ctx.Height++
	testing.SetContext(ctx)
}

func TestLinearStreamLifecycleAndSolvency(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_lin")
	bob := testutils.TestAddress("bob_lin")
	ro := banker.NewReadonlyBanker()
	bobStart := ro.GetCoin(bob, DenomUGNOT)
	vaultStart := ro.GetCoin(realmAddr, DenomUGNOT)

	// 10 GNOT over 1000s with 200s cliff
	id := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 200, 1000, "linear", 0, true, "Core Dev Salary")
	uassert.Equal(t, uint64(1), id)
	uassert.Equal(t, int64(1), activeCount)
	uassert.Equal(t, int64(10_000_000), TrackedLiability())
	uassert.Equal(t, vaultStart+10_000_000, VaultBalance())

	// Before cliff (t = +100s): claimable is 0
	advanceSeconds(100)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "hourglass: nothing claimable yet", func() {
		Withdraw(cross(cur), id)
	})

	// Unauthorized caller cannot withdraw
	testing.SetRealm(testing.NewUserRealm(alice))
	advanceSeconds(150) // t = +250s (past cliff -> 2.5 GNOT vested)
	uassert.AbortsWithMessage(t, cur, "hourglass: only the stream recipient can withdraw", func() {
		Withdraw(cross(cur), id)
	})

	// Bob withdraws at t = +250s -> 2.5 GNOT
	testing.SetRealm(testing.NewUserRealm(bob))
	w1 := Withdraw(cross(cur), id)
	uassert.Equal(t, int64(2_500_000), w1)
	uassert.Equal(t, bobStart+2_500_000, ro.GetCoin(bob, DenomUGNOT))
	uassert.Equal(t, int64(7_500_000), TrackedLiability())

	// Immediate second withdraw at same timestamp aborts
	uassert.AbortsWithMessage(t, cur, "hourglass: nothing claimable yet", func() {
		Withdraw(cross(cur), id)
	})

	// Advance past end (t = +1050s) -> remaining 7.5 GNOT settled with zero dust
	advanceSeconds(800)
	w2 := Withdraw(cross(cur), id)
	uassert.Equal(t, int64(7_500_000), w2)
	uassert.Equal(t, bobStart+10_000_000, ro.GetCoin(bob, DenomUGNOT))
	uassert.Equal(t, int64(0), activeCount)
	uassert.Equal(t, int64(0), TrackedLiability())
	uassert.Equal(t, vaultStart, VaultBalance())
}

func TestAllFourCurveShapesOnChain(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_shapes")
	bob := testutils.TestAddress("bob_shapes")

	// Create 4 parallel 10 GNOT / 1000s streams
	idLin := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 0, 1000, "linear", 0, false, "Linear")
	idStep := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 0, 1000, "stepped", 4, false, "Stepped 4")
	idBack := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 0, 1000, "backloaded", 0, false, "Backloaded")
	idFront := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 0, 1000, "frontloaded", 0, false, "Frontloaded")

	// At 50% elapsed (500s):
	// Linear = 5.0 GNOT | Stepped(4) = 5.0 GNOT | Backloaded = 2.5 GNOT | Frontloaded = 7.5 GNOT
	advanceSeconds(500)
	testing.SetRealm(testing.NewUserRealm(bob))

	uassert.Equal(t, int64(5_000_000), Withdraw(cross(cur), idLin))
	uassert.Equal(t, int64(5_000_000), Withdraw(cross(cur), idStep))
	uassert.Equal(t, int64(2_500_000), Withdraw(cross(cur), idBack))
	uassert.Equal(t, int64(7_500_000), Withdraw(cross(cur), idFront))

	// At 70% elapsed (700s):
	// Stepped(4) still at 2/4 = 50% (next step is 750s) -> nothing new claimable
	advanceSeconds(200)
	uassert.AbortsWithMessage(t, cur, "hourglass: nothing claimable yet", func() {
		Withdraw(cross(cur), idStep)
	})

	// At 100% elapsed (1000s): every stream pays out exact remainder down to 1 ugnot
	advanceSeconds(300)
	uassert.Equal(t, int64(5_000_000), Withdraw(cross(cur), idLin))
	uassert.Equal(t, int64(5_000_000), Withdraw(cross(cur), idStep))
	uassert.Equal(t, int64(7_500_000), Withdraw(cross(cur), idBack))
	uassert.Equal(t, int64(2_500_000), Withdraw(cross(cur), idFront))
	uassert.Equal(t, int64(0), activeCount)
	uassert.Equal(t, int64(0), TrackedLiability())
}

func TestCancelPullOverPushAndConservation(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_cancel")
	bob := testutils.TestAddress("bob_cancel")
	ro := banker.NewReadonlyBanker()
	aliceStart := ro.GetCoin(alice, DenomUGNOT)
	bobStart := ro.GetCoin(bob, DenomUGNOT)

	// 10 GNOT backloaded stream over 1000s
	id := fundAndCreate(cross(cur), alice, bob, 10_000_000, 0, 0, 1000, "backloaded", 0, true, "Cancelable Backloaded")

	// Advance to 500s -> 2.5 GNOT vested, 7.5 GNOT unvested
	advanceSeconds(500)

	// Non-sender cannot cancel
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "hourglass: only the stream sender can cancel", func() {
		Cancel(cross(cur), id)
	})

	// Alice cancels -> gets 7.5 GNOT refunded immediately; 2.5 GNOT remains locked for Bob
	testing.SetRealm(testing.NewUserRealm(alice))
	vestedLocked, refunded := Cancel(cross(cur), id)
	uassert.Equal(t, int64(2_500_000), vestedLocked)
	uassert.Equal(t, int64(7_500_000), refunded)
	uassert.Equal(t, aliceStart+7_500_000, ro.GetCoin(alice, DenomUGNOT))
	uassert.Equal(t, int64(1), activeCount) // still active until Bob pulls his 2.5 GNOT
	uassert.Equal(t, int64(2_500_000), TrackedLiability())

	// Double cancel aborts
	uassert.AbortsWithMessage(t, cur, "hourglass: stream is already canceled", func() {
		Cancel(cross(cur), id)
	})

	// Even after stream end (+2000s), Bob's claim is frozen at 2.5 GNOT
	advanceSeconds(2000)
	testing.SetRealm(testing.NewUserRealm(bob))
	pulled := Withdraw(cross(cur), id)
	uassert.Equal(t, int64(2_500_000), pulled)
	uassert.Equal(t, bobStart+2_500_000, ro.GetCoin(bob, DenomUGNOT))
	uassert.Equal(t, int64(0), activeCount)
	uassert.Equal(t, int64(0), TrackedLiability())
	// Conservation: refunded + pulled == total
	uassert.Equal(t, int64(10_000_000), refunded+pulled)
}

func TestCancelBeforeCliffRefundsFull(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_cliff_c")
	bob := testutils.TestAddress("bob_cliff_c")

	id := fundAndCreate(cross(cur), alice, bob, 4_000_000, 0, 500, 1000, "linear", 0, true, "Cliff Cancel")
	advanceSeconds(250) // still locked in cliff

	testing.SetRealm(testing.NewUserRealm(alice))
	vested, refunded := Cancel(cross(cur), id)
	uassert.Equal(t, int64(0), vested)
	uassert.Equal(t, int64(4_000_000), refunded)
	uassert.Equal(t, int64(0), activeCount)
	uassert.Equal(t, int64(0), TrackedLiability())
}

func TestIrrevocableGrantCannotBeCanceled(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_irrev")
	bob := testutils.TestAddress("bob_irrev")

	id := fundAndCreate(cross(cur), alice, bob, 2_000_000, 0, 0, 1000, "frontloaded", 0, false, "Irrevocable Grant")
	advanceSeconds(100)

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "hourglass: stream is irrevocable and cannot be canceled", func() {
		Cancel(cross(cur), id)
	})
}

func TestTransferRecipient(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_tr")
	bob := testutils.TestAddress("bob_tr")
	carol := testutils.TestAddress("carol_tr")
	ro := banker.NewReadonlyBanker()
	carolStart := ro.GetCoin(carol, DenomUGNOT)

	id := fundAndCreate(cross(cur), alice, bob, 6_000_000, 0, 0, 600, "linear", 0, false, "Transferable")

	// Alice cannot transfer Bob's stream
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "hourglass: only the current recipient can transfer ownership", func() {
		TransferRecipient(cross(cur), id, carol)
	})

	// Bob transfers to Carol
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "hourglass: cannot transfer recipient to stream sender", func() {
		TransferRecipient(cross(cur), id, alice)
	})
	TransferRecipient(cross(cur), id, carol)

	advanceSeconds(300) // 3 GNOT vested
	// Bob can no longer withdraw
	uassert.AbortsWithMessage(t, cur, "hourglass: only the stream recipient can withdraw", func() {
		Withdraw(cross(cur), id)
	})
	// Carol withdraws successfully
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.Equal(t, int64(3_000_000), Withdraw(cross(cur), id))
	uassert.Equal(t, carolStart+3_000_000, ro.GetCoin(carol, DenomUGNOT))

	// Address index reflects Carol, no longer Bob
	uassert.True(t, strings.Contains(ListByAddressJSON(carol.String(), "recipient"), `"id":1`))
	uassert.Equal(t, "[]", ListByAddressJSON(bob.String(), "recipient"))
}

func TestTopUpActiveStream(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_top")
	bob := testutils.TestAddress("bob_top")

	id := fundAndCreate(cross(cur), alice, bob, 4_000_000, 0, 0, 1000, "linear", 0, true, "Bonus TopUp")
	advanceSeconds(500) // 2 GNOT vested

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(2_000_000), Withdraw(cross(cur), id))

	// Alice tops up +6 GNOT -> total becomes 10 GNOT (at 50% elapsed, 5 GNOT vested -> 3 GNOT immediately claimable!)
	testing.IssueCoins(realmAddr, chain.Coins{{Denom: DenomUGNOT, Amount: 6_000_000}})
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 6_000_000}})
	newTotal := TopUp(cross(cur), id)
	uassert.Equal(t, int64(10_000_000), newTotal)

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.Equal(t, int64(3_000_000), Withdraw(cross(cur), id))

	advanceSeconds(500) // End -> final 5 GNOT
	uassert.Equal(t, int64(5_000_000), Withdraw(cross(cur), id))
	uassert.Equal(t, int64(0), TrackedLiability())
}

func TestSecurityGuardsRejectInvalidCalls(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_sec")
	bob := testutils.TestAddress("bob_sec")

	// 1. Reject cross-realm (non-EOA) call to CreateStream (phantom-envelope guard)
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/attacker/mitm"))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "hourglass: CreateStream must be invoked via direct user call (maketx call)", func() {
		CreateStream(cross(cur), bob, 0, 0, 100, "linear", 0, true, "MITM")
	})

	// 2. Reject empty send
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginSend(chain.Coins{})
	uassert.AbortsWithMessage(t, cur, "hourglass: must attach ugnot with -send", func() {
		CreateStream(cross(cur), bob, 0, 0, 100, "linear", 0, true, "Empty")
	})

	// 3. Reject non-ugnot denom
	testing.SetOriginSend(chain.Coins{{Denom: "uatom", Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "hourglass: only native ugnot deposits are accepted", func() {
		CreateStream(cross(cur), bob, 0, 0, 100, "linear", 0, true, "WrongDenom")
	})

	// 4. Reject self-stream
	testing.SetOriginSend(chain.Coins{{Denom: DenomUGNOT, Amount: 1_000_000}})
	uassert.AbortsWithMessage(t, cur, "hourglass: sender and recipient must be different addresses", func() {
		CreateStream(cross(cur), alice, 0, 0, 100, "linear", 0, true, "Self")
	})
}

func TestJSONQueriesAndRenderSanitization(cur realm, t *testing.T) {
	defer resetVault()

	alice := testutils.TestAddress("alice_ui")
	bob := testutils.TestAddress("bob_ui")

	// Create stream with malicious XSS/Markdown injection attempt in label
	xssLabel := `<script>x</script> | [evil](javascript:alert(1))`
	id := fundAndCreate(cross(cur), alice, bob, 5_000_000, 0, 100, 1000, "stepped", 5, true, xssLabel)
	advanceSeconds(400)

	// Verify JSON APIs
	overview := GetOverviewJSON()
	uassert.True(t, strings.Contains(overview, `"totalStreams":1`))
	uassert.True(t, strings.Contains(overview, `"activeStreams":1`))
	uassert.True(t, strings.Contains(overview, `"solvent":true`))

	streamJSON := GetStreamJSON(id)
	uassert.True(t, strings.Contains(streamJSON, `"shape":"stepped"`))
	uassert.True(t, strings.Contains(streamJSON, `"steps":5`))
	uassert.True(t, strings.Contains(streamJSON, `"vested":2000000`))

	listJSON := ListStreamsJSON(0, 10)
	uassert.True(t, strings.HasPrefix(listJSON, "[{"))
	uassert.True(t, strings.HasSuffix(listJSON, "}]"))

	// Verify gnoweb Render routes
	home := Render("")
	uassert.True(t, strings.Contains(home, "Hourglass — Programmable Vesting Curves"))
	uassert.True(t, strings.Contains(home, "<gno-columns>"))
	uassert.True(t, strings.Contains(home, `<gno-form exec="CreateStream">`))
	uassert.False(t, strings.Contains(home, "<script>"), "raw script tag must be escaped in home table")
	uassert.False(t, strings.Contains(home, "[evil]("), "raw markdown link injection must be escaped in home table")

	detail := Render("stream/1")
	uassert.True(t, strings.Contains(detail, "![Hourglass Vesting Curve](data:image/svg+xml;base64,"))
	uassert.True(t, strings.Contains(detail, "Withdraw 2.000000 GNOT"))

	gallery := Render("curves")
	uassert.True(t, strings.Contains(gallery, "Linear + 20% Cliff"))
	uassert.True(t, strings.Contains(gallery, "Backloaded (t^2 Convex)"))

	portfolio := Render("address/" + bob.String())
	uassert.True(t, strings.Contains(portfolio, "Incoming Streams"))
	uassert.True(t, strings.Contains(portfolio, "#1"))
}
