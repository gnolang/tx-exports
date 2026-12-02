package axon_test

import (
	"chain"
	"strconv"
	"strings"
	"testing"

	lib "gno.land/p/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v0"
	core "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon/v0"
	sub "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon_sub/v0"
	vault "gno.land/r/g17eyqvaxkmuz6lw4u24j2cnuld04q5wz0tz9rmv/axon_vault/v0"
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
	core.CreateTopic(cross(cur), vault.Topic) // idempotent
	gID, bID := sub.RegisterSelf(cross(cur), owner, 3)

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

// Test08OutboxGetters: the Phase 2 daemon getters reflect the outbox
// queue exactly: a fresh event appears in EventsSinceJSON and
// PendingDeliveriesJSON, and disappears from the pending queue once
// its failure is marked.
func Test08OutboxGetters(cur realm, t *testing.T) {
	if got := core.PendingDeliveriesJSON(); got != "[]" {
		t.Fatalf("pending not empty at start: %s", got)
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
	if got := core.PendingDeliveriesJSON(); got != "[]" {
		t.Fatalf("pending not drained: %s", got)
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

// Test06RenderAndJSON: smoke over the gnoweb pages and CLI getters.
func Test06RenderAndJSON(cur realm, t *testing.T) {
	home := core.Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("home render missing inline SVG")
	}
	if !strings.Contains(core.JobsJSON(), "\"name\":\"vault\"") {
		t.Fatalf("JobsJSON missing vault job")
	}
	if !strings.Contains(core.Render("job/1"), "vault") {
		t.Fatalf("job page missing vault")
	}
	if !strings.HasPrefix(core.DLQJSON(), "[") {
		t.Fatalf("DLQJSON malformed")
	}
	if !strings.Contains(core.TopicsJSON(), "\"name\":\"vault.tick\"") {
		t.Fatalf("TopicsJSON missing vault.tick")
	}
}
