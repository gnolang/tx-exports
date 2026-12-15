package streamkeep

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
	"time"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1mtmrdmqfu0aryqfl4aw65n35haw2wdjkh5p4cp")
	carol = address("g1w4ek2u33ta047h6lta047h6lta047h6ldvdwpn")
)

func resetState() {
	streams = nil
	events = nil
	nextStreamID = 1
	nextEventID = 1
	totalDepositedUgnot = 0
	totalWithdrawnUgnot = 0
	totalRefundedUgnot = 0
}

func actAs(addr address, sendUgnot int64) {
	ctx := testing.GetContext()
	ctx.OriginCaller = addr
	ctx.CurrentRealm = testing.NewUserRealm(addr)
	if sendUgnot > 0 {
		ctx.OriginSend = chain.NewCoins(chain.NewCoin("ugnot", sendUgnot))
		ctx.OriginSpend = nil
	} else {
		ctx.OriginSend = nil
		ctx.OriginSpend = nil
	}
	testing.SetContext(ctx)
}

func advanceSec(secs int64) {
	ctx := testing.GetContext()
	ctx.Time = ctx.Time.Add(time.Duration(secs) * time.Second)
	ctx.Height += secs / 5
	testing.SetContext(ctx)
}

func mustPanic(t *testing.T, name, substr string, fn func()) {
	t.Helper()
	var msg string
	func() {
		defer func() {
			if r := recover(); r != nil {
				switch v := r.(type) {
				case string:
					msg = v
				case error:
					msg = v.Error()
				default:
					msg = "panicked"
				}
			}
		}()
		fn()
	}()
	if msg == "" {
		t.Fatalf("%s: expected panic containing %q, did not panic", name, substr)
	}
	if substr != "" && !strings.Contains(msg, substr) {
		t.Fatalf("%s: expected panic %q, got %q", name, substr, msg)
	}
}

func TestCreateAndLinearWithdraw(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 1000000)))

	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Payroll", 0, 0, 100, true)
	if id != 1 || StreamCount() != 1 {
		t.Fatalf("unexpected stream id/count: %d / %d", id, StreamCount())
	}

	advanceSec(50)
	actAs(bob, 0)
	claimed := Withdraw(cross(cur), id, 0)
	if claimed != 500000 {
		t.Fatalf("midpoint claim got %d, want 500000", claimed)
	}

	advanceSec(60)
	actAs(bob, 0)
	rem := Withdraw(cross(cur), id, 0)
	if rem != 500000 {
		t.Fatalf("final claim got %d, want 500000", rem)
	}
}

func TestCliffBlocksEarlyWithdrawAndUnlocksAtCliff(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 2000000)))

	actAs(alice, 2000000)
	id := CreateStream(cross(cur), bob, "Grant", 0, 30, 100, true)

	advanceSec(29)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mustPanic(t, "pre-cliff withdraw", "nothing withdrawable yet", func() {
		withdraw(b, cur.Address(), bob, id, 0)
	})

	advanceSec(1) // now = 30 == cliff
	actAs(bob, 0)
	claimed := Withdraw(cross(cur), id, 0)
	if claimed != 600000 {
		t.Fatalf("cliff unlock claim got %d, want 600000", claimed)
	}
}

func TestCancelSplitsAndConservesBalance(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	rb := banker.NewReadonlyBanker()
	startRealmBal := rb.GetCoin(realmAddr, "ugnot")
	startAlice := rb.GetCoin(alice, "ugnot")
	startBob := rb.GetCoin(bob, "ugnot")

	deposit := int64(4000000)
	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", deposit)))

	actAs(alice, deposit)
	id := CreateStream(cross(cur), bob, "Audit Sprint", 0, 0, 100, true)

	advanceSec(25)
	actAs(bob, 0)
	w1 := Withdraw(cross(cur), id, 400000) // partial claim 0.4 GNOT out of 1.0 GNOT vested
	if w1 != 400000 {
		t.Fatalf("partial withdraw got %d, want 400000", w1)
	}

	advanceSec(50) // total 75s elapsed -> 3.0 GNOT vested, 2.6 GNOT accrued unwithdrawn, 1.0 GNOT unvested
	actAs(alice, 0)
	toRec, toSend := Cancel(cross(cur), id)
	if toRec != 2600000 || toSend != 1000000 {
		t.Fatalf("cancel split got (%d, %d), want (2600000, 1000000)", toRec, toSend)
	}

	endRealm := rb.GetCoin(realmAddr, "ugnot")
	endAlice := rb.GetCoin(alice, "ugnot")
	endBob := rb.GetCoin(bob, "ugnot")

	if endRealm != startRealmBal {
		t.Fatalf("realm leaked coins: got %d, want %d", endRealm, startRealmBal)
	}
	if endAlice-startAlice != 1000000 {
		t.Fatalf("alice refund delta got %d, want 1000000", endAlice-startAlice)
	}
	if endBob-startBob != 3000000 {
		t.Fatalf("bob total delta got %d, want 3000000", endBob-startBob)
	}
}

func TestIrrevocableCannotBeCanceled(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Irrevocable Grant", 0, 10, 100, false)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mustPanic(t, "cancel irrevocable", "irrevocable", func() {
		cancel(b, cur.Address(), alice, id)
	})
}

func TestTopUpExtendsStreamBalance(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 3000000)))

	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Retainer", 0, 0, 100, true)

	actAs(alice, 2000000)
	newTot := TopUp(cross(cur), id)
	if newTot != 3000000 {
		t.Fatalf("newTotal got %d, want 3000000", newTot)
	}

	advanceSec(50)
	actAs(bob, 0)
	claimed := Withdraw(cross(cur), id, 0)
	if claimed != 1500000 {
		t.Fatalf("post-topup claim got %d, want 1500000", claimed)
	}
}

func TestTransferRecipientSwitchesPayee(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Transferable", 0, 0, 100, true)

	actAs(bob, 0)
	TransferRecipient(cross(cur), id, carol)

	advanceSec(40)
	// Old recipient bob must fail.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mustPanic(t, "old recipient blocked", "only recipient", func() {
		withdraw(b, cur.Address(), bob, id, 0)
	})

	// New recipient carol succeeds.
	actAs(carol, 0)
	claimed := Withdraw(cross(cur), id, 0)
	if claimed != 400000 {
		t.Fatalf("carol claim got %d, want 400000", claimed)
	}
}

func TestUnauthorizedWithdrawAndCancelRejected(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Protected", 0, 0, 100, true)
	advanceSec(50)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	// Carol cannot withdraw Bob's stream.
	mustPanic(t, "carol withdraw", "only recipient", func() {
		withdraw(b, cur.Address(), carol, id, 0)
	})

	// Bob cannot cancel Alice's stream.
	mustPanic(t, "bob cancel", "only sender", func() {
		cancel(b, cur.Address(), bob, id)
	})
}

func TestValidationGuardsPanicCleanly(cur realm, t *testing.T) {
	resetState()
	mustPanic(t, "zero deposit", "must attach > 0 ugnot", func() {
		createStream(alice, bob, 0, "Zero", 0, 0, 100, true)
	})
	mustPanic(t, "self stream", "must differ", func() {
		createStream(alice, alice, 1000, "Self", 0, 0, 100, true)
	})
	mustPanic(t, "short duration", "durationSec", func() {
		createStream(alice, bob, 1000, "Short", 0, 0, 5, true)
	})
	mustPanic(t, "cliff > duration", "cliffSec", func() {
		createStream(alice, bob, 1000, "BadCliff", 0, 200, 100, true)
	})
}

func TestRenderAndJSONQueries(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 2500000)))
	actAs(alice, 2500000)
	id := CreateStream(cross(cur), bob, "Core \"Payroll\"", 0, 0, 100, true)
	advanceSec(20)

	home := Render("")
	if !strings.Contains(home, "StreamKeep") || !strings.Contains(home, "Core \"Payroll\"") {
		t.Fatalf("Render home missing expected text")
	}
	detail := Render("?stream=1")
	if !strings.Contains(detail, "Stream #1") || !strings.Contains(detail, string(bob)) {
		t.Fatalf("Render detail missing expected info")
	}
	evPage := Render("?tab=events")
	if !strings.Contains(evPage, "CREATED") {
		t.Fatalf("Render events missing CREATED")
	}
	addrPage := Render("?addr=" + string(bob))
	if !strings.Contains(addrPage, "Recipient") {
		t.Fatalf("Render addr filter missing Recipient")
	}

	stats := StatsJSON()
	if !strings.Contains(stats, `"streamCount":1`) || !strings.Contains(stats, `"totalDepositedUgnot":2500000`) {
		t.Fatalf("unexpected StatsJSON: %s", stats)
	}
	list := StreamsJSON(10)
	if !strings.Contains(list, `"label":"Core \"Payroll\""`) {
		t.Fatalf("StreamsJSON failed escaping: %s", list)
	}
	single := StreamJSON(id)
	if !strings.Contains(single, `"id":1`) {
		t.Fatalf("StreamJSON missing id: %s", single)
	}
	evs := EventsJSON(10)
	if !strings.Contains(evs, `"kind":"CREATED"`) {
		t.Fatalf("EventsJSON missing event: %s", evs)
	}
}

func TestScheduledFutureStartBlocksWithdrawUntilStart(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Future", 50, 0, 100, true)

	advanceSec(40)
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mustPanic(t, "scheduled before start", "nothing withdrawable", func() {
		withdraw(b, cur.Address(), bob, id, 0)
	})

	advanceSec(60)
	actAs(bob, 0)
	got := Withdraw(cross(cur), id, 0)
	if got != 500000 {
		t.Fatalf("scheduled midpoint got %d, want 500000", got)
	}
}

func TestTopUpCanceledStreamPanics(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 2000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "SoonCanceled", 0, 0, 100, true)
	actAs(alice, 0)
	Cancel(cross(cur), id)

	mustPanic(t, "topup canceled", "canceled", func() {
		topUp(alice, id, 1000000)
	})
}

func TestDoubleCancelAndWithdrawAfterCancelPanic(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "OneShotCancel", 0, 0, 100, true)
	advanceSec(20)
	actAs(alice, 0)
	Cancel(cross(cur), id)

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	mustPanic(t, "double cancel", "already canceled", func() {
		cancel(b, cur.Address(), alice, id)
	})
	mustPanic(t, "withdraw after cancel", "already canceled", func() {
		withdraw(b, cur.Address(), bob, id, 0)
	})
}

func TestTransferRecipientGuards(cur realm, t *testing.T) {
	resetState()
	testing.IssueCoins(cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", 1000000)))
	actAs(alice, 1000000)
	id := CreateStream(cross(cur), bob, "Guards", 0, 0, 100, true)

	mustPanic(t, "transfer to sender", "cannot be sender", func() {
		transferRecipient(bob, id, alice)
	})
	mustPanic(t, "transfer to self", "unchanged", func() {
		transferRecipient(bob, id, bob)
	})
	mustPanic(t, "non-recipient transfer", "only current recipient", func() {
		transferRecipient(carol, id, alice)
	})
}

func TestMultiStreamVaultConservationInvariant(cur realm, t *testing.T) {
	resetState()
	realmAddr := cur.Address()
	rb := banker.NewReadonlyBanker()
	baseVault := rb.GetCoin(realmAddr, "ugnot")

	testing.IssueCoins(realmAddr, chain.NewCoins(chain.NewCoin("ugnot", 6500000)))

	actAs(alice, 2000000)
	id1 := CreateStream(cross(cur), bob, "S1", 0, 0, 100, true)
	actAs(alice, 3000000)
	id2 := CreateStream(cross(cur), carol, "S2", 0, 20, 100, false)
	actAs(alice, 1000000)
	id3 := CreateStream(cross(cur), bob, "S3", 0, 0, 100, true)

	advanceSec(50)
	actAs(alice, 500000)
	TopUp(cross(cur), id3)

	actAs(bob, 0)
	Withdraw(cross(cur), id1, 250000)
	actAs(carol, 0)
	Withdraw(cross(cur), id2, 0)
	actAs(alice, 0)
	Cancel(cross(cur), id3)

	expectedLocked := totalDepositedUgnot - totalWithdrawnUgnot - totalRefundedUgnot
	actualDelta := rb.GetCoin(realmAddr, "ugnot") - baseVault
	if actualDelta != expectedLocked {
		t.Fatalf("conservation mismatch: vault delta=%d, expected=%d", actualDelta, expectedLocked)
	}
}

func TestRenderNotFoundReturnsFriendlyMessage(cur realm, t *testing.T) {
	resetState()
	out := Render("?stream=999")
	if !strings.Contains(out, "Stream not found") {
		t.Fatalf("expected Stream not found, got %s", out)
	}
}
