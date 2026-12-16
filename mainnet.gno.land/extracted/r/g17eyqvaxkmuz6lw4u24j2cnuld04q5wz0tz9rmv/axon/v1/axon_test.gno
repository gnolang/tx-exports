package axon_test

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
	core "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v1"
	sub "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon_sub/v1"
	vault "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon_vault/v1"
)

var (
	owner       = address("g1dmt3gfjxh34mzn58rkpxmacc4sytkns86d3h6f")
	keeperRealm = testing.NewCodeRealm("gno.land/r/keepertest/v0")
	vaultJobID  uint64
)

// Test01MoneyLoop is the full payout rehearsal in the test VM:
// FundJob -> ExecuteJob -> ClaimRewards -> WithdrawJob, checking the
// conservation invariant at every step.
func Test01MoneyLoop(cur realm, t *testing.T) {
	vaultJobID = vault.RegisterSelf(cross(cur), owner, 0, 200_000)

	// Back the realm's bank account so RealmSend payouts can move. The
	// realm's true in-VM address comes from a crossing SelfAddress call.
	coreAddr := address(core.SelfAddress(cross(cur)))
	testing.IssueCoins(coreAddr, chain.NewCoins(chain.NewCoin("ugnot", 500_000)))

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 500_000)))
	if bal := core.FundJob(cross(cur), vaultJobID); bal != 500_000 {
		t.Fatalf("fund: balance = %d", bal)
	}
	if ok, bank, obl := core.BalanceInvariant(cross(cur)); !ok || bank != 500_000 || obl != 500_000 {
		t.Fatalf("invariant after fund: ok=%v bank=%d obl=%d", ok, bank, obl)
	}

	vault.Accrue(cross(cur), vault.Threshold)
	if ready, _ := core.CheckJob(vaultJobID); !ready {
		t.Fatalf("job not ready after accrual")
	}

	keeper := keeperRealm.Address()
	testing.SetRealm(keeperRealm)
	if res := core.ExecuteJob(cross(cur), vaultJobID); res != "executed:tick-1" {
		t.Fatalf("execute: %q", res)
	}
	if vault.Ticks() != 1 {
		t.Fatalf("vault ticks = %d", vault.Ticks())
	}
	if got := core.JobBalance(vaultJobID); got != 300_000 {
		t.Fatalf("job balance after execute = %d", got)
	}
	if got := core.PendingOf(keeper); got != 200_000 {
		t.Fatalf("keeper pending = %d", got)
	}
	// PerformUpkeep published one tick event into the bus outbox.
	if info := core.TopicInfo(vault.Topic); info.Events != 1 {
		t.Fatalf("vault.tick events = %d", info.Events)
	}
	if core.LastEventID() != 1 {
		t.Fatalf("last event id = %d", core.LastEventID())
	}

	if claimed := core.ClaimRewards(cross(cur)); claimed != 200_000 {
		t.Fatalf("claimed = %d", claimed)
	}
	testing.SetRealm(keeperRealm)
	if ok, bank, obl := core.BalanceInvariant(cross(cur)); !ok || bank != 300_000 || obl != 300_000 {
		t.Fatalf("invariant after claim: ok=%v bank=%d obl=%d", ok, bank, obl)
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	if w := core.WithdrawJob(cross(cur), vaultJobID); w != 300_000 {
		t.Fatalf("withdrew = %d", w)
	}
	if ok, bank, obl := core.BalanceInvariant(cross(cur)); !ok || bank != 0 || obl != 0 {
		t.Fatalf("invariant after withdraw: ok=%v bank=%d obl=%d", ok, bank, obl)
	}
}

// Test02BusIsolation: Publish only writes the outbox; each delivery
// is its own step. The panic subscriber's DeliverTo aborts (caught
// here with the test-VM revive), MarkDeliveryFailed dead-letters and
// counts it, and after its budget it is quarantined — while the
// healthy subscriber keeps receiving.
func Test02BusIsolation(cur realm, t *testing.T) {
	core.CreateTopic(cross(cur), vault.Topic, owner, true) // idempotent
	gID, bID := sub.RegisterSelf(cross(cur), owner, 3, 0)

	// vault.tick is ACL-mode in v1: publish as the topic owner
	// (the owner address is always allowed).
	testing.SetRealm(testing.NewUserRealm(owner))
	for i := 0; i < 3; i++ {
		evID := core.Publish(cross(cur), vault.Topic, "evt")
		if got := core.DeliverTo(cross(cur), evID, gID); got != "delivered" {
			t.Fatalf("deliver good %d = %q", i, got)
		}
		if r := revive(func() { core.DeliverTo(cross(cur), evID, bID) }); r == nil {
			t.Fatalf("deliver bad %d did not abort", i)
		}
		if got := core.MarkDeliveryFailed(cross(cur), evID, bID); got != "marked-failed" {
			t.Fatalf("mark failed %d = %q", i, got)
		}
		// Anti-replay: the entry is consumed; a second mark is a no-op
		// and must not double-count the failure.
		if got := core.MarkDeliveryFailed(cross(cur), evID, bID); got != "not-pending" {
			t.Fatalf("double mark %d = %q", i, got)
		}
		if core.SubFailures(bID) != i+1 {
			t.Fatalf("failures after double mark = %d, want %d", core.SubFailures(bID), i+1)
		}
	}
	if sub.GoodCount() != 3 {
		t.Fatalf("good received = %d", sub.GoodCount())
	}
	if core.SubFailures(bID) != 3 || !core.SubQuarantined(bID) {
		t.Fatalf("bad sub failures=%d quarantined=%v", core.SubFailures(bID), core.SubQuarantined(bID))
	}
	if core.DLQLen() != 3 {
		t.Fatalf("dlq len = %d", core.DLQLen())
	}
	if core.SubReceived(gID) != 3 {
		t.Fatalf("core-side good received = %d", core.SubReceived(gID))
	}
	if !strings.Contains(sub.GoodLast(), "vault.tick:evt") {
		t.Fatalf("good last = %q", sub.GoodLast())
	}

	// A quarantined subscriber is not even snapshotted as pending.
	// (Realm is still the topic owner from the loop setup above,
	// so this publish passes the topic's ACL.)
	evID := core.Publish(cross(cur), vault.Topic, "evt")
	if got := core.DeliverTo(cross(cur), evID, bID); got != "not-pending" {
		t.Fatalf("deliver to quarantined = %q", got)
	}
	if sub.BadCalls() != 3 {
		t.Fatalf("quarantined sub called again: %d", sub.BadCalls())
	}
	if got := core.DeliverTo(cross(cur), evID, gID); got != "delivered" {
		t.Fatalf("deliver good after quarantine = %q", got)
	}
	if sub.GoodCount() != 4 {
		t.Fatalf("good received after quarantine = %d", sub.GoodCount())
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	core.ResetCircuit(cross(cur), bID)
	if core.SubFailures(bID) != 0 || core.SubQuarantined(bID) {
		t.Fatalf("circuit not reset")
	}
}

// Test03DLQRingBuffer: 105 failing deliveries against a high-budget
// panic subscriber keep the DLQ capped at lib.DLQCapacity, holding the
// most recent consecutive events.
func Test03DLQRingBuffer(cur realm, t *testing.T) {
	ringSub := sub.RegisterRingBad(cross(cur), owner)
	for i := 0; i < 105; i++ {
		evID := core.Publish(cross(cur), "ring.topic", "r")
		if r := revive(func() { core.DeliverTo(cross(cur), evID, ringSub) }); r == nil {
			t.Fatalf("ring deliver %d did not abort", i)
		}
		core.MarkDeliveryFailed(cross(cur), evID, ringSub)
	}
	if core.DLQLen() != lib.DLQCapacity {
		t.Fatalf("dlq len = %d, want %d", core.DLQLen(), lib.DLQCapacity)
	}
	d := core.DLQ()
	if d[len(d)-1].EventID-d[0].EventID != uint64(lib.DLQCapacity-1) {
		t.Fatalf("ring not consecutive: first=%d last=%d", d[0].EventID, d[len(d)-1].EventID)
	}
	if sub.Bad2Calls() != 105 {
		t.Fatalf("bad2 calls = %d", sub.Bad2Calls())
	}
}

// Test04ExecuteCircuitBreaker: executing a target that always aborts
// fails the whole call atomically (no revive on-chain in v1.8.0): the
// job balance and keeper pending are untouched. The keeper then files
// ReportJobFailure; at the failure budget the job auto-pauses. The
// owner can resume it. Non-owners cannot pause.
func Test04ExecuteCircuitBreaker(cur realm, t *testing.T) {
	brokenID := vault.RegisterBroken(cross(cur), owner, 50_000, 2)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 200_000)))
	core.FundJob(cross(cur), brokenID)

	keeper := keeperRealm.Address()
	testing.SetRealm(keeperRealm)
	testing.SetHeight(1000)
	for i := 1; i <= 2; i++ {
		if r := revive(func() { core.ExecuteJob(cross(cur), brokenID) }); r == nil {
			t.Fatalf("execute %d did not abort", i)
		}
		if got := core.JobBalance(brokenID); got != 200_000 {
			t.Fatalf("balance moved by aborted execute: %d", got)
		}
		if got := core.PendingOf(keeper); got != 0 {
			t.Fatalf("keeper credited by aborted execute: %d", got)
		}
		want := "reported"
		if i == 2 {
			want = "reported:auto-paused"
		}
		if res := core.ReportJobFailure(cross(cur), brokenID); res != want {
			t.Fatalf("report %d = %q, want %q", i, res, want)
		}
		// Anti-spam: a second report in the same block is refused.
		if res := core.ReportJobFailure(cross(cur), brokenID); i == 1 && res != "already-reported-this-block" {
			t.Fatalf("same-block report = %q", res)
		}
		testing.SetHeight(1000 + int64(i))
	}
	if res := core.ExecuteJob(cross(cur), brokenID); res != "paused" {
		t.Fatalf("after budget, execute = %q, want paused", res)
	}
	if vault.BrokenCalls() != 2 {
		t.Fatalf("broken calls = %d", vault.BrokenCalls())
	}

	// A stranger cannot pause or resume.
	stranger := testing.NewCodeRealm("gno.land/r/stranger/v0")
	testing.SetRealm(stranger)
	if r := revive(func() { core.PauseJob(cross(cur), brokenID) }); r == nil {
		t.Fatalf("stranger pause did not abort")
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	core.ResumeJob(cross(cur), brokenID)
	testing.SetRealm(keeperRealm)
	if r := revive(func() { core.ExecuteJob(cross(cur), brokenID) }); r == nil {
		t.Fatalf("execute after resume did not abort")
	}
	if res := core.ReportJobFailure(cross(cur), brokenID); res != "reported" {
		t.Fatalf("report after resume = %q", res)
	}
}

// Test05SubscriberCap: a topic holds at most MaxSubscribersPerTopic
// subscriptions; the next one aborts.
func Test05SubscriberCap(cur realm, t *testing.T) {
	// vault.tick already has good+bad from Test02.
	for i := 0; i < lib.MaxSubscribersPerTopic-2; i++ {
		sub.RegisterOne(cross(cur), owner)
	}
	if info := core.TopicInfo(vault.Topic); info.Subscribers != lib.MaxSubscribersPerTopic {
		t.Fatalf("subscribers = %d, want cap %d", info.Subscribers, lib.MaxSubscribersPerTopic)
	}
	if r := revive(func() { sub.RegisterOne(cross(cur), owner) }); r == nil {
		t.Fatalf("subscription beyond cap did not abort")
	}
}

// Test07ReentrancyGuard: a target that calls ExecuteJob for its own
// job from inside PerformUpkeep is turned away by the per-job
// executing guard; the reward is credited exactly once.
func Test07ReentrancyGuard(cur realm, t *testing.T) {
	loopyID := vault.RegisterLoopy(cross(cur), owner, 40_000)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	core.FundJob(cross(cur), loopyID)

	keeper := keeperRealm.Address()
	testing.SetRealm(keeperRealm)
	if res := core.ExecuteJob(cross(cur), loopyID); res != "executed:loop" {
		t.Fatalf("outer execute = %q", res)
	}
	if got := vault.LoopyInner(); got != "executing" {
		t.Fatalf("inner execute = %q, want executing (guard)", got)
	}
	if vault.LoopyCalls() != 1 {
		t.Fatalf("PerformUpkeep ran %d times", vault.LoopyCalls())
	}
	if info := core.JobInfo(loopyID); info.Executions != 1 {
		t.Fatalf("executions = %d", info.Executions)
	}
	if got := core.PendingOf(keeper); got != 40_000 {
		t.Fatalf("keeper pending = %d, want exactly one reward", got)
	}
	if got := core.JobBalance(loopyID); got != 60_000 {
		t.Fatalf("loopy balance = %d", got)
	}
}

// Test08OutboxGetters: the daemon getters reflect the outbox queue
// exactly: a fresh event appears in EventsSinceJSON and
// PendingDeliveriesJSON, and disappears from the pending queue once
// its failure is marked.
func Test08OutboxGetters(cur realm, t *testing.T) {
	// v1 note: unlike v0 (whose global outbox evicted the vault
	// events during Test03), per-topic retention keeps older topics'
	// pending deliveries alive — so this test asserts on ITS OWN
	// probe event rather than on a globally empty queue. It also
	// pins the phantom-pending fix: subscriptions created after an
	// event was published must not report as pending for it.
	if strings.Contains(core.PendingDeliveriesJSON(), "getter-probe") {
		t.Fatalf("probe payload present before publish")
	}
	evID := core.Publish(cross(cur), "ring.topic", "getter-probe")
	if !strings.Contains(core.EventsSinceJSON(evID-1), "\"payload\":\"getter-probe\"") {
		t.Fatalf("EventsSinceJSON missing fresh event: %s", core.EventsSinceJSON(evID-1))
	}
	if got := core.EventsSinceJSON(evID); got != "[]" {
		t.Fatalf("EventsSinceJSON(evID) = %s, want []", got)
	}
	p := core.PendingDeliveriesJSON()
	if !strings.Contains(p, "\"eventId\":"+strconv.Itoa(int(evID))) || !strings.Contains(p, "\"topic\":\"ring.topic\"") {
		t.Fatalf("PendingDeliveriesJSON missing probe: %s", p)
	}
	ringSub := uint64(3) // bad2, subscribed in Test03 after good=1, bad=2
	if r := revive(func() { core.DeliverTo(cross(cur), evID, ringSub) }); r == nil {
		t.Fatalf("ring deliver did not abort")
	}
	if got := core.MarkDeliveryFailed(cross(cur), evID, ringSub); got != "marked-failed" {
		t.Fatalf("mark = %q", got)
	}
	if strings.Contains(core.PendingDeliveriesJSON(), "\"eventId\":"+strconv.Itoa(int(evID))) {
		t.Fatalf("pending not drained for probe event: %s", core.PendingDeliveriesJSON())
	}
}

// Test09CheckJobBalanceGate: a job whose balance cannot cover its
// reward must NOT report ready (anti gas-drain: a daemon polling
// ReadyJobsJSON would otherwise burn its own gas on ExecuteJob
// transactions that can only fail soft). Topping the balance up to
// the reward flips it ready.
func Test09CheckJobBalanceGate(cur realm, t *testing.T) {
	gatedID := vault.RegisterBrokenNamed(cross(cur), owner, "gated", 50_000, 3)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 10_000)))
	core.FundJob(cross(cur), gatedID) // 10_000 < reward 50_000

	if ready, _ := core.CheckJob(gatedID); ready {
		t.Fatalf("underfunded job reported ready")
	}
	if strings.Contains(core.ReadyJobsJSON(), "\"name\":\"gated\"") {
		t.Fatalf("underfunded job present in ReadyJobsJSON")
	}

	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 40_000)))
	core.FundJob(cross(cur), gatedID) // total 50_000 == reward
	if ready, _ := core.CheckJob(gatedID); !ready {
		t.Fatalf("fully funded job not ready")
	}
	if !strings.Contains(core.ReadyJobsJSON(), "\"name\":\"gated\"") {
		t.Fatalf("fully funded job missing from ReadyJobsJSON")
	}
}

// Test10WithdrawReentrancyBlocked: CRITICAL regression — a target
// whose owner is itself tries to WithdrawJob from inside
// PerformUpkeep. The executing guard must abort the whole execution:
// balance intact, no keeper reward credited.
func Test10WithdrawReentrancyBlocked(cur realm, t *testing.T) {
	drainerID := vault.RegisterDrainer(cross(cur), 10_000)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	core.FundJob(cross(cur), drainerID)

	keeper := keeperRealm.Address()
	pendingBefore := core.PendingOf(keeper)
	testing.SetRealm(keeperRealm)
	if r := revive(func() { core.ExecuteJob(cross(cur), drainerID) }); r == nil {
		t.Fatalf("drainer execution did not abort — the withdraw drain was NOT blocked")
	}
	if got := core.JobBalance(drainerID); got != 100_000 {
		t.Fatalf("drainer balance = %d, want 100000 (funds must be intact)", got)
	}
	if got := core.PendingOf(keeper); got != pendingBefore {
		t.Fatalf("keeper pending changed %d -> %d on aborted execution", pendingBefore, got)
	}
}

// Test11DeliveryReentrancyBlocked: a handler that tries to
// re-deliver its own in-progress delivery from inside OnEvent must
// be refused (no recursive invocation, no double count). If the
// handler dead-letters itself mid-delivery, that outcome is honored
// (DeliverTo completes conditionally) instead of being overwritten
// with "delivered".
func Test11DeliveryReentrancyBlocked(cur realm, t *testing.T) {
	sneakyID := sub.RegisterSneaky(cross(cur), owner)

	testing.SetRealm(testing.NewUserRealm(owner))
	evID := core.Publish(cross(cur), "sneaky.tick", "sneak-1")
	if res := core.DeliverTo(cross(cur), evID, sneakyID); res != "resolved-during-delivery" {
		t.Fatalf("sneaky DeliverTo = %q, want resolved-during-delivery (self-mark honored)", res)
	}
	if got := sub.SneakyInnerDeliver(); got != "delivering" {
		t.Fatalf("inner DeliverTo = %q, want \"delivering\" (flag refusal, no recursion)", got)
	}
	if got := sub.SneakyInnerMark(); got != "marked-failed" {
		t.Fatalf("inner MarkDeliveryFailed = %q, want marked-failed (its own wish)", got)
	}
	if got := sub.SneakyReceived(); got != 1 {
		t.Fatalf("sneaky received = %d, want exactly 1 (no recursive delivery)", got)
	}
	if got := core.SubFailures(sneakyID); got != 1 {
		t.Fatalf("sneaky failures = %d, want 1 (the self-mark)", got)
	}
	if res := core.MarkDeliveryFailed(cross(cur), evID, sneakyID); res != "not-pending" {
		t.Fatalf("post-delivery mark = %q, want not-pending", res)
	}
}

// Test12SubDrainerBlocked (v1): a handler whose subscription owner
// is its own realm tries to WithdrawSub from inside OnEvent. The
// delivering guard must abort the delivery: escrow intact, relayer
// unpaid. The positive control — the same realm withdrawing outside
// OnEvent — must succeed.
func Test12SubDrainerBlocked(cur realm, t *testing.T) {
	drainerSub := sub.RegisterSubDrainer(cross(cur), 50_000)

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 200_000)))
	if bal := core.FundSub(cross(cur), drainerSub); bal != 200_000 {
		t.Fatalf("fund sub: balance = %d", bal)
	}

	keeper := keeperRealm.Address()
	pendingBefore := core.PendingOf(keeper)
	evID := core.Publish(cross(cur), "drainer.tick", "bait")
	testing.SetRealm(keeperRealm)
	if r := revive(func() { core.DeliverTo(cross(cur), evID, drainerSub) }); r == nil {
		t.Fatalf("drainer delivery did not abort — the WithdrawSub drain was NOT blocked")
	}
	if got := core.SubBalance(drainerSub); got != 200_000 {
		t.Fatalf("sub escrow = %d, want 200000 (funds must be intact)", got)
	}
	if got := core.PendingOf(keeper); got != pendingBefore {
		t.Fatalf("relayer pending changed %d -> %d on aborted delivery", pendingBefore, got)
	}
	if got := core.MarkDeliveryFailed(cross(cur), evID, drainerSub); got != "marked-failed" {
		t.Fatalf("mark after drain attempt = %q", got)
	}

	// Positive control: outside OnEvent the owner realm withdraws fine.
	coreAddr := address(core.SelfAddress(cross(cur)))
	testing.IssueCoins(coreAddr, chain.NewCoins(chain.NewCoin("ugnot", 200_000)))
	if w := sub.WithdrawDrainerSub(cross(cur)); w != 200_000 {
		t.Fatalf("owner withdraw outside delivery = %d", w)
	}
	if got := core.SubBalance(drainerSub); got != 0 {
		t.Fatalf("sub escrow after withdraw = %d", got)
	}
}

// Test13UnsubscribeBalanceGuard (v1): a subscription holding a
// delivery balance cannot be unsubscribed (funds would be locked
// forever); after withdrawing, unsubscribe succeeds.
func Test13UnsubscribeBalanceGuard(cur realm, t *testing.T) {
	core.CreateTopic(cross(cur), "guard.topic", owner, true)
	guardSub := sub.RegisterGoodOn(cross(cur), owner, "guard.topic", 10_000)

	coreAddr := address(core.SelfAddress(cross(cur)))
	testing.IssueCoins(coreAddr, chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	core.FundSub(cross(cur), guardSub)

	if r := revive(func() { core.Unsubscribe(cross(cur), guardSub) }); r == nil {
		t.Fatalf("unsubscribe with balance > 0 did not abort — funds could be locked")
	}
	if w := core.WithdrawSub(cross(cur), guardSub); w != 100_000 {
		t.Fatalf("withdraw sub = %d", w)
	}
	core.Unsubscribe(cross(cur), guardSub) // must succeed now
	if info := core.TopicInfo("guard.topic"); info.Subscribers != 0 {
		t.Fatalf("subscribers after unsubscribe = %d", info.Subscribers)
	}
}

// Test14DeliveryMoneyCycle (v1): the full fee-sponsored delivery
// loop — FundSub -> Publish -> DeliverTo (relayer paid) ->
// ClaimRewards -> WithdrawSub — with the unified invariant holding.
func Test14DeliveryMoneyCycle(cur realm, t *testing.T) {
	core.CreateTopic(cross(cur), "pay.topic", owner, true)
	paySub := sub.RegisterGoodOn(cross(cur), owner, "pay.topic", 50_000)

	// Top the realm bank up to cover all outstanding obligations
	// plus this test's funding, so the invariant can hold exactly.
	coreAddr := address(core.SelfAddress(cross(cur)))
	_, bank, obl := core.BalanceInvariant(cross(cur))
	need := obl + 200_000 - bank
	if need > 0 {
		testing.IssueCoins(coreAddr, chain.NewCoins(chain.NewCoin("ugnot", need)))
	}

	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 200_000)))
	core.FundSub(cross(cur), paySub)
	if ok, _, _ := core.BalanceInvariant(cross(cur)); !ok {
		t.Fatalf("invariant broken after FundSub")
	}

	keeper := keeperRealm.Address()
	pendingBefore := core.PendingOf(keeper)
	evID := core.Publish(cross(cur), "pay.topic", "paid-1")
	testing.SetRealm(keeperRealm)
	if got := core.DeliverTo(cross(cur), evID, paySub); got != "delivered" {
		t.Fatalf("paid delivery = %q", got)
	}
	if got := core.SubBalance(paySub); got != 150_000 {
		t.Fatalf("sub balance after paid delivery = %d, want 150000", got)
	}
	if got := core.PendingOf(keeper); got != pendingBefore+50_000 {
		t.Fatalf("relayer pending = %d, want %d (+50000)", got, pendingBefore+50_000)
	}
	if claimed := core.ClaimRewards(cross(cur)); claimed != pendingBefore+50_000 {
		t.Fatalf("claimed = %d", claimed)
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	if w := core.WithdrawSub(cross(cur), paySub); w != 150_000 {
		t.Fatalf("withdraw sub = %d", w)
	}
	if ok, _, _ := core.BalanceInvariant(cross(cur)); !ok {
		t.Fatalf("invariant broken at end of delivery money cycle")
	}

	// A funded-out incentivized subscription refuses delivery
	// BEFORE the handler runs (no gas burned on unpayable work).
	evID2 := core.Publish(cross(cur), "pay.topic", "paid-2")
	testing.SetRealm(keeperRealm)
	if got := core.DeliverTo(cross(cur), evID2, paySub); got != "insufficient-balance" {
		t.Fatalf("funded-out delivery = %q, want insufficient-balance", got)
	}
}

// Test15TopicACLAndOutboxIsolation (v1): a restricted topic rejects
// publishers outside its ACL while its owner and allowed publishers
// pass; per-topic outboxes evict independently — a flood on topic B
// (past its own 32-event retention) never evicts topic A's events.
func Test15TopicACLAndOutboxIsolation(cur realm, t *testing.T) {
	core.CreateTopic(cross(cur), "acl.topic", owner, false)

	// The creating context is the core realm itself in tests; the
	// stranger realm is neither owner nor ACL'd.
	stranger := testing.NewCodeRealm("gno.land/r/stranger/v0")
	testing.SetRealm(stranger)
	if r := revive(func() { core.Publish(cross(cur), "acl.topic", "spam") }); r == nil {
		t.Fatalf("stranger publish on restricted topic did not abort")
	}
	// The topic owner (a user) may publish: source falls back to the
	// owner address, which the ACL check honors.
	testing.SetRealm(testing.NewUserRealm(owner))
	if evID := core.Publish(cross(cur), "acl.topic", "from-owner"); evID == 0 {
		t.Fatalf("owner publish returned 0")
	}
	// Owner allows the stranger realm's pkgpath; publish then works.
	core.AllowPublisher(cross(cur), "acl.topic", "gno.land/r/stranger/v0")
	testing.SetRealm(stranger)
	if evID := core.Publish(cross(cur), "acl.topic", "from-stranger"); evID == 0 {
		t.Fatalf("allowed stranger publish returned 0")
	}
	// Revoke closes the door again.
	testing.SetRealm(testing.NewUserRealm(owner))
	core.RevokePublisher(cross(cur), "acl.topic", "gno.land/r/stranger/v0")
	testing.SetRealm(stranger)
	if r := revive(func() { core.Publish(cross(cur), "acl.topic", "spam2") }); r == nil {
		t.Fatalf("revoked stranger publish did not abort")
	}

	// Per-topic outbox isolation.
	testing.SetRealm(testing.NewUserRealm(owner))
	core.CreateTopic(cross(cur), "iso-a.topic", owner, true)
	core.CreateTopic(cross(cur), "iso-b.topic", owner, true)
	subA := sub.RegisterGoodOn(cross(cur), owner, "iso-a.topic", 0)
	evA := core.Publish(cross(cur), "iso-a.topic", "precious")
	var firstB uint64
	for i := 0; i < 40; i++ {
		id := core.Publish(cross(cur), "iso-b.topic", "flood")
		if i == 0 {
			firstB = id
		}
	}
	// Topic B evicted its own oldest events (retention 32 < 40)...
	if got := core.DeliverTo(cross(cur), firstB, subA); got != "unknown-event" {
		t.Fatalf("topic B oldest event = %q, want unknown-event (evicted)", got)
	}
	// ...while topic A's single event survived the flood untouched.
	if got := core.DeliverTo(cross(cur), evA, subA); got != "delivered" {
		t.Fatalf("topic A event after B flood = %q, want delivered", got)
	}
}

// Test16RelayerAllowlist (v1): with an empty allowlist, attested
// reports stay open (v0 behavior). Once the owner lists relayers,
// strangers are rejected, listed relayers pass, and the owner always
// passes (the anti-deadlock escape hatch) — on both the job side
// (ReportJobFailure) and the subscription side (MarkDeliveryFailed).
func Test16RelayerAllowlist(cur realm, t *testing.T) {
	allowID := vault.RegisterBrokenNamed(cross(cur), owner, "allowjob", 50_000, 3)
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100_000)))
	core.FundJob(cross(cur), allowID)

	keeper := keeperRealm.Address()
	stranger := testing.NewCodeRealm("gno.land/r/stranger/v0")

	// Empty allowlist: a stranger's report is accepted (open, v0).
	testing.SetRealm(stranger)
	testing.SetHeight(2000)
	if res := core.ReportJobFailure(cross(cur), allowID); res != "reported" {
		t.Fatalf("open report by stranger = %q", res)
	}
	// Owner lists the keeper as relayer.
	testing.SetRealm(testing.NewUserRealm(owner))
	core.AddJobRelayer(cross(cur), allowID, keeper)
	// Stranger is now rejected.
	testing.SetRealm(stranger)
	testing.SetHeight(2001)
	if r := revive(func() { core.ReportJobFailure(cross(cur), allowID) }); r == nil {
		t.Fatalf("unlisted stranger report did not abort after allowlist set")
	}
	// Listed keeper passes.
	testing.SetRealm(keeperRealm)
	testing.SetHeight(2002)
	if res := core.ReportJobFailure(cross(cur), allowID); res != "reported" {
		t.Fatalf("listed keeper report = %q", res)
	}
	// Owner always passes (escape hatch) — third failure auto-pauses.
	testing.SetRealm(testing.NewUserRealm(owner))
	testing.SetHeight(2003)
	if res := core.ReportJobFailure(cross(cur), allowID); res != "reported:auto-paused" {
		t.Fatalf("owner report = %q", res)
	}

	// Subscription side: the panic sub from Test02 (circuit reset).
	badID := sub.BadSubID()
	evID := core.Publish(cross(cur), vault.Topic, "allowlist-probe")
	testing.SetRealm(keeperRealm)
	if r := revive(func() { core.DeliverTo(cross(cur), evID, badID) }); r == nil {
		t.Fatalf("bad delivery did not abort")
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	core.AddSubRelayer(cross(cur), badID, keeper)
	testing.SetRealm(stranger)
	if r := revive(func() { core.MarkDeliveryFailed(cross(cur), evID, badID) }); r == nil {
		t.Fatalf("unlisted stranger mark did not abort after allowlist set")
	}
	testing.SetRealm(keeperRealm)
	if got := core.MarkDeliveryFailed(cross(cur), evID, badID); got != "marked-failed" {
		t.Fatalf("listed keeper mark = %q", got)
	}
	// Owner escape hatch on the sub side too. (Published as the
	// topic owner: vault.tick is ACL-mode in v1.)
	testing.SetRealm(testing.NewUserRealm(owner))
	evID2 := core.Publish(cross(cur), vault.Topic, "allowlist-probe-2")
	testing.SetRealm(keeperRealm)
	if r := revive(func() { core.DeliverTo(cross(cur), evID2, badID) }); r == nil {
		t.Fatalf("bad delivery 2 did not abort")
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	if got := core.MarkDeliveryFailed(cross(cur), evID2, badID); got != "marked-failed" {
		t.Fatalf("owner mark = %q", got)
	}
}

// Test17QuarantinedDeliveryNoExtraFailure (v1 wart fix): a delivery
// that is still pending when its subscriber gets quarantined must
// resolve as "quarantined" WITHOUT counting another failure or
// adding a DLQ entry (in v0 this path inflated the counter to 4/3).
func Test17QuarantinedDeliveryNoExtraFailure(cur realm, t *testing.T) {
	core.CreateTopic(cross(cur), "wart.topic", owner, true)
	wartSub := sub.RegisterBadOn(cross(cur), owner, "wart.topic", 2)

	// Publish three events up front: all three snapshot the sub as
	// pending while it is still healthy.
	ev1 := core.Publish(cross(cur), "wart.topic", "w1")
	ev2 := core.Publish(cross(cur), "wart.topic", "w2")
	ev3 := core.Publish(cross(cur), "wart.topic", "w3")
	for i, ev := range []uint64{ev1, ev2} {
		if r := revive(func() { core.DeliverTo(cross(cur), ev, wartSub) }); r == nil {
			t.Fatalf("wart delivery %d did not abort", i)
		}
		core.MarkDeliveryFailed(cross(cur), ev, wartSub)
	}
	if core.SubFailures(wartSub) != 2 || !core.SubQuarantined(wartSub) {
		t.Fatalf("wart sub failures=%d quarantined=%v, want 2/true", core.SubFailures(wartSub), core.SubQuarantined(wartSub))
	}
	dlqBefore := core.DLQLen()
	if got := core.DeliverTo(cross(cur), ev3, wartSub); got != "quarantined" {
		t.Fatalf("stale delivery to quarantined sub = %q", got)
	}
	if core.SubFailures(wartSub) != 2 {
		t.Fatalf("failures inflated past budget: %d (the v0 4/3 wart)", core.SubFailures(wartSub))
	}
	if core.DLQLen() != dlqBefore {
		t.Fatalf("DLQ grew on quarantined delivery: %d -> %d", dlqBefore, core.DLQLen())
	}
}

// Test06RenderAndJSON: smoke over the gnoweb Control Center pages
// and CLI getters (runs last; earlier tests populated the state).
func Test06RenderAndJSON(cur realm, t *testing.T) {
	home := core.Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing inline SVG")
	}
	if !strings.Contains(home, "axon v1") {
		t.Fatalf("home render missing v1 title")
	}
	if !strings.Contains(core.JobsJSON(), "\"name\":\"vault\"") {
		t.Fatalf("JobsJSON missing vault job")
	}
	if !strings.Contains(core.Render("job/1"), "vault") {
		t.Fatalf("job page missing vault")
	}
	jobsPage := core.Render("jobs")
	if !strings.Contains(jobsPage, "$help&func=FundJob") || !strings.Contains(jobsPage, "| Phase |") {
		t.Fatalf("jobs page missing table or $help actions")
	}
	topicsPage := core.Render("topics")
	if !strings.Contains(topicsPage, "OPEN") || !strings.Contains(topicsPage, "$help&func=ResetCircuit") {
		t.Fatalf("topics page missing mode or reset action")
	}
	if !strings.Contains(core.Render("outbox"), "| Status |") {
		t.Fatalf("outbox page missing status table")
	}
	if !strings.Contains(core.Render("history"), "| Result |") {
		t.Fatalf("history page missing result table")
	}
	if !strings.HasPrefix(core.DLQJSON(), "[") {
		t.Fatalf("DLQJSON malformed")
	}
	if !strings.Contains(core.TopicsJSON(), "\"name\":\"vault.tick\"") {
		t.Fatalf("TopicsJSON missing vault.tick")
	}
	if !strings.Contains(core.TopicsJSON(), "\"openPublish\":true") {
		t.Fatalf("TopicsJSON missing v1 openPublish field")
	}
}
