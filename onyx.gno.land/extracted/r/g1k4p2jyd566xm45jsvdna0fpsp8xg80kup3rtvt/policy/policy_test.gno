package policy

import (
	"crypto/bech32"
	"strings"
	"testing"
	"time"
)

// testAddress derives a deterministic test address from a short name:
// the name padded to 20 bytes, bech32-encoded with HRP "g". Same
// construction as the canonical test helper.
func testAddress(name string) address {
	if len(name) > 20 {
		panic("address name cannot be greater than 20 bytes")
	}
	addr := []byte("____________________")
	copy(addr[:], name)
	converted, err := bech32.ConvertBits(addr, 8, 5, true)
	if err != nil {
		panic(err)
	}
	enc, err := bech32.Encode("g", converted)
	if err != nil {
		panic(err)
	}
	return address(enc)
}

// assertAborts fails the test unless fn aborts with exactly msg.
// Panics that cross a realm boundary become aborts, which recover()
// cannot catch — only Gno's revive() can. (Same mechanism as the
// canonical uassert.AbortsWithMessage.)
func assertAborts(cur realm, t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort %q, function did not abort", msg)
	}
	got, ok := r.(string)
	if !ok {
		if err, ok := r.(error); ok {
			got = err.Error()
		} else {
			t.Fatalf("expected abort %q, got non-string abort value", msg)
		}
	}
	if got != msg {
		t.Fatalf("expected abort %q, got %q", msg, got)
	}
}

// Realm switching.
//
// testing.SetRealm mutates the frame's cur value. A helper MUST receive
// `cur` as a parameter for the switch to stick: a helper without cur
// switches only its own throwaway frame and the override dies when it
// returns (proven by experiment). Every crossing call below is
// preceded, in the same function, by the asX(cur) switch that the
// callee's guard expects.
func asOwner(cur realm) {
	testing.SetRealm(testing.NewUserRealm(ownerAddr))
}

func asUser(cur realm, name string) {
	testing.SetRealm(testing.NewUserRealm(testAddress(name)))
}

// asVault switches the caller to this policy realm itself, so a
// direct AuthorizeSpend / AuthorizeProposed call passes the vault
// check against the spoofed vaultPkgPath (see resetTestState).
func asVault(cur realm) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/policy"))
}

// resetTestState restores production defaults. NOTE on vaultPkgPath:
// unit tests call policy functions directly, so the caller is spoofed
// to the policy realm itself (asVault). The real vault binding is
// covered by the vault package integration tests, and
// TestAuthorizeSpendNonVault proves the check rejects anyone else.
func resetTestState() {
	paused = false
	spendCap = defaultSpendCap
	periodSec = defaultPeriodSec
	threshold = defaultThreshold
	delaySec = defaultDelaySec
	periodStart = 0
	spentInPeriod = 0
	destinations = nil
	proposals = nil
	nextProposalID = 1
	ownerAddr = "g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt"
	vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/policy"
}

func destAddr() address {
	return testAddress("dest")
}

func setupAllowlist(cur realm, t *testing.T) {
	asOwner(cur)
	AddDestination(cross(cur), destAddr())
}

func TestAuthorizeSpendUnderCap(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)

	asVault(cur)
	executed, id := AuthorizeSpend(cross(cur), 50, destAddr(), "small rebalance")
	if !executed {
		t.Fatalf("expected immediate execution")
	}
	if id != 0 {
		t.Fatalf("expected id 0, got %d", id)
	}
	if SpentInPeriod() != 50 {
		t.Fatalf("expected spent 50, got %d", SpentInPeriod())
	}
}

func TestAuthorizeSpendOverCap(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetCap(cross(cur), 100, 86400)

	asVault(cur)
	executed, _ := AuthorizeSpend(cross(cur), 60, destAddr(), "first")
	if !executed {
		t.Fatalf("expected first spend to execute")
	}
	assertAborts(cur, t, "spend cap exceeded", func() {
		asVault(cur)
		AuthorizeSpend(cross(cur), 50, destAddr(), "second")
	})
	if SpentInPeriod() != 60 {
		t.Fatalf("expected spent 60, got %d", SpentInPeriod())
	}
}

func TestAuthorizeSpendNonAllowlisted(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	assertAborts(cur, t, "destination not allowlisted", func() {
		asVault(cur)
		AuthorizeSpend(cross(cur), 10, destAddr(), "nowhere")
	})
}

func TestAuthorizeSpendPaused(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	Pause(cross(cur))
	if !IsPaused() {
		t.Fatalf("expected paused")
	}

	assertAborts(cur, t, "treasury is paused", func() {
		asVault(cur)
		AuthorizeSpend(cross(cur), 10, destAddr(), "too late")
	})
}

func TestAuthorizeSpendNonVault(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	// Restore the real vault binding: a direct test call must fail.
	vaultPkgPath = "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/vault"
	setupAllowlist(cur, t)

	assertAborts(cur, t, "only the vault may call policy", func() {
		asVault(cur)
		AuthorizeSpend(cross(cur), 10, destAddr(), "spoof")
	})
}

func TestProposeAndExecute(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetThreshold(cross(cur), 100, 3600)

	asVault(cur)
	executed, id := AuthorizeSpend(cross(cur), 150, destAddr(), "big rebalance")
	if executed {
		t.Fatalf("expected a proposal, not immediate execution")
	}
	if id != 1 {
		t.Fatalf("expected proposal id 1, got %d", id)
	}

	// Too early: timelock has not expired.
	assertAborts(cur, t, "timelock not expired", func() {
		asVault(cur)
		AuthorizeProposed(cross(cur), id)
	})

	// Fast-forward the proposal past its delay (test-only state edit,
	// same pattern as the atomicswap timelock tests).
	proposals[0].ExecuteAfter = time.Now().Unix() - 1
	asVault(cur)
	amount, dest := AuthorizeProposed(cross(cur), id)
	if amount != 150 {
		t.Fatalf("expected amount 150, got %d", amount)
	}
	if dest != destAddr() {
		t.Fatalf("expected dest %s, got %s", destAddr(), dest)
	}
	if SpentInPeriod() != 150 {
		t.Fatalf("expected spent 150, got %d", SpentInPeriod())
	}

	// Double execution is rejected.
	assertAborts(cur, t, "proposal already executed", func() {
		asVault(cur)
		AuthorizeProposed(cross(cur), id)
	})
}

func TestVeto(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetThreshold(cross(cur), 100, 3600)

	asVault(cur)
	_, id := AuthorizeSpend(cross(cur), 150, destAddr(), "veto me")
	asOwner(cur)
	Veto(cross(cur), id)
	p, ok := GetProposal(id)
	if !ok {
		t.Fatalf("expected proposal to exist")
	}
	if !p.Vetoed {
		t.Fatalf("expected vetoed")
	}

	proposals[0].ExecuteAfter = time.Now().Unix() - 1
	assertAborts(cur, t, "proposal vetoed", func() {
		asVault(cur)
		AuthorizeProposed(cross(cur), id)
	})
}

func TestVetoNonOwner(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetThreshold(cross(cur), 100, 3600)
	asVault(cur)
	_, id := AuthorizeSpend(cross(cur), 150, destAddr(), "veto me")

	assertAborts(cur, t, "only the owner", func() {
		asUser(cur, "mallory")
		Veto(cross(cur), id)
	})
}

func TestSetCapNonOwner(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()

	assertAborts(cur, t, "only the owner", func() {
		asUser(cur, "mallory")
		SetCap(cross(cur), 1, 1)
	})
}

func TestPeriodRollover(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetCap(cross(cur), 100, 86400)

	asVault(cur)
	AuthorizeSpend(cross(cur), 60, destAddr(), "first period")
	if SpentInPeriod() != 60 {
		t.Fatalf("expected spent 60, got %d", SpentInPeriod())
	}

	// Move the period start into the past: the next spend opens a
	// fresh period with a full budget.
	periodStart = time.Now().Unix() - periodSec - 1
	asVault(cur)
	executed, _ := AuthorizeSpend(cross(cur), 60, destAddr(), "new period")
	if !executed {
		t.Fatalf("expected spend in the new period")
	}
	if SpentInPeriod() != 60 {
		t.Fatalf("expected spent 60 in new period, got %d", SpentInPeriod())
	}
}

func TestAddDestinationDuplicate(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)

	assertAborts(cur, t, "destination already allowlisted", func() {
		asOwner(cur)
		AddDestination(cross(cur), destAddr())
	})
}

func TestRender(cur realm, t *testing.T) {
	defer resetTestState()
	resetTestState()
	setupAllowlist(cur, t)
	asOwner(cur)
	SetThreshold(cross(cur), 100, 3600)
	asVault(cur)
	AuthorizeSpend(cross(cur), 150, destAddr(), "render | check")

	home := Render("")
	if !strings.Contains(home, "Policy") {
		t.Fatalf("render missing title: %q", home)
	}
	if !strings.Contains(home, "10000000") {
		t.Fatalf("render missing spend cap: %q", home)
	}
	detail := Render("1")
	if !strings.Contains(detail, "render \\| check") {
		t.Fatalf("render detail missing escaped reason: %q", detail)
	}
	if strings.Contains(detail, "render | check") {
		t.Fatalf("render leaked unescaped reason: %q", detail)
	}
}
