package agentvault

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
)

func TestAgentVault(cur realm, t *testing.T) {
	// Package-level tests run with cur == the realm itself and
	// cur.Previous() == the EOA origin; owner is set explicitly
	// to simulate the deployer key. Note: testing.SetRealm overrides
	// are frame-scoped, so abort assertions use inline revive() calls.
	me := testutils.TestAddress("owner")
	owner = me
	myAgent := testutils.TestAddress("my_agent")
	vendor := testutils.TestAddress("vendor")

	testing.SetOriginCaller(me)
	testing.SetRealm(testing.NewUserRealm(me))

	// Fund the vault. In the test environment cur.Address() is a synthetic
	// realm identity, so credit the real package address that banker
	// SendCoins resolves for the realm.
	testing.IssueCoins(
		chain.PackageAddress("gno.land/r/g1ye3g80l6h3xzhh0jsn3d7als50anehzt83y9yr/agentvault"),
		chain.Coins{{Denom: "ugnot", Amount: 50000}},
	)

	// 1. Owner configures policy: 1000/tx, 2400 daily bucket.
	Configure(cross(cur), myAgent, 1000, 2400)

	// 2. Non-owner Configure must abort.
	testing.SetOriginCaller(myAgent)
	testing.SetRealm(testing.NewUserRealm(myAgent))
	if r := revive(func() { Configure(cross(cur), myAgent, 1000, 2400) }); r == nil || r.(string) != "unauthorized" {
		t.Fatalf("expected unauthorized abort, got: %v", r)
	}

	// 3. Agent spends 3 times, draining the bucket.
	Spend(cross(cur), vendor, 1000, "task-1")
	Spend(cross(cur), vendor, 1000, "task-2")
	Spend(cross(cur), vendor, 400, "task-3")
	if available != 0 {
		t.Fatalf("expected available=0, got %d", available)
	}

	// 4. Empty bucket blocks further spend.
	if r := revive(func() { Spend(cross(cur), vendor, 1, "should-fail") }); r == nil || r.(string) != "capguard: rate limit exceeded" {
		t.Fatalf("expected rate limit abort, got: %v", r)
	}

	// 5. Per-tx cap blocks even with a full bucket.
	// Test time is frozen; rewind lastUpdate relative to it.
	lastUpdate = time.Now().Unix()
	if r := revive(func() { Spend(cross(cur), vendor, 1001, "too-big") }); r == nil || r.(string) != "capguard: paused or exceeds maxPerTx" {
		t.Fatalf("expected maxPerTx abort, got: %v", r)
	}

	// 6. Bucket refills linearly: 6h later = 600 ugnot.
	lastUpdate -= 21600
	Spend(cross(cur), vendor, 600, "recovered-spend")
	if available != 0 {
		t.Fatalf("expected available=0 after refill spend, got %d", available)
	}

	// 7. Kill switch blocks all spending.
	testing.SetOriginCaller(me)
	testing.SetRealm(testing.NewUserRealm(me))
	SetPaused(cross(cur), true)
	testing.SetOriginCaller(myAgent)
	testing.SetRealm(testing.NewUserRealm(myAgent))
	if r := revive(func() { Spend(cross(cur), vendor, 100, "blocked") }); r == nil || r.(string) != "capguard: paused or exceeds maxPerTx" {
		t.Fatalf("expected paused abort, got: %v", r)
	}

	// 8. Resume, then owner withdraws.
	testing.SetOriginCaller(me)
	testing.SetRealm(testing.NewUserRealm(me))
	SetPaused(cross(cur), false)
	Withdraw(cross(cur), 10000)

	// 9. Render shows the dashboard.
	out := Render(cur, "")
	for _, want := range []string{"AgentVault", "ACTIVE"} {
		if !strings.Contains(out, want) {
			t.Fatalf("Render output missing %q:\n%s", want, out)
		}
	}
}

func TestDeposit(cur realm, t *testing.T) {
	user := testutils.TestAddress("user")
	testing.SetOriginCaller(user)
	testing.SetRealm(testing.NewUserRealm(user))

	// Deposit with ugnot attached must succeed (AssertOriginCall requires
	// the call to sit directly in the test body).
	testing.SetOriginSend(chain.Coins{{Denom: "ugnot", Amount: 12345}})
	Deposit(cross(cur))
	testing.SetOriginSend(nil)
}
