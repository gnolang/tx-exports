package vault

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"testing"

	policy "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/policy"
	receipt "gno.land/r/g1k4p2jyd566xm45jsvdna0fpsp8xg80kup3rtvt/receipt"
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
	testing.SetRealm(testing.NewUserRealm(policy.Owner()))
}

func asAgent(cur realm) {
	testing.SetRealm(testing.NewUserRealm(Agent()))
}

func asUser(cur realm, name string) {
	testing.SetRealm(testing.NewUserRealm(testAddress(name)))
}

// NOTE on test isolation: gno test shares one VM across the test
// functions of a package, so policy / receipt / bank state persists
// between tests. Every test therefore uses a UNIQUE destination
// address, a generous cap, and RELATIVE assertions (balance/count
// deltas) instead of absolute values. The pause test runs last because
// Pause is permanent by design.

func vaultAddr() address {
	return chain.PackageAddress(vaultPkgPath)
}

func destFor(name string) address {
	return testAddress(name)
}

// setup funds the vault and configures policy: dest allowlisted,
// huge cap (accumulated spending across tests must never hit it),
// threshold 500 ugnot, no timelock delay.
func setup(cur realm, t *testing.T, destName string) address {
	dest := destFor(destName)
	testing.IssueCoins(vaultAddr(), chain.NewCoins(chain.NewCoin("ugnot", 100_000_000)))
	asOwner(cur)
	policy.AddDestination(cross(cur), dest)
	policy.SetCap(cross(cur), 1_000_000_000, 86400)
	policy.SetThreshold(cross(cur), 500, 0)
	return dest
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, "ugnot")
}

func TestExecuteUnderCap(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-exec")
	beforeVault := balanceOf(vaultAddr())
	beforeReceipts := receipt.Count()

	asAgent(cur)
	executed, id := Execute(cross(cur), 100, dest, "small rebalance")
	if !executed {
		t.Fatalf("expected immediate execution")
	}
	if id != 0 {
		t.Fatalf("expected id 0, got %d", id)
	}
	if balanceOf(dest) != 100 {
		t.Fatalf("expected dest balance 100, got %d", balanceOf(dest))
	}
	if balanceOf(vaultAddr()) != beforeVault-100 {
		t.Fatalf("expected vault balance %d, got %d", beforeVault-100, balanceOf(vaultAddr()))
	}
	if receipt.Count() != beforeReceipts+1 {
		t.Fatalf("expected receipts %d, got %d", beforeReceipts+1, receipt.Count())
	}
	r := receipt.Recent(1)[0]
	if r.Action != "execute" || r.Amount != 100 || r.Reason != "small rebalance" {
		t.Fatalf("unexpected newest receipt: %+v", r)
	}
}

func TestExecuteNonAgent(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-nonagent")

	assertAborts(cur, t, "only the steward agent", func() {
		asUser(cur, "mallory")
		Execute(cross(cur), 100, dest, "spoof")
	})
}

func TestExecuteOverCap(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-cap")
	// Shrink the cap to just above what was already spent, so this
	// test's own two spends straddle the boundary.
	spent := policy.SpentInPeriod()
	asOwner(cur)
	policy.SetCap(cross(cur), spent+500, 86400)

	asAgent(cur)
	executed, _ := Execute(cross(cur), 400, dest, "first")
	if !executed {
		t.Fatalf("expected first spend to execute")
	}
	assertAborts(cur, t, "spend cap exceeded", func() {
		asAgent(cur)
		Execute(cross(cur), 400, dest, "second")
	})
	if balanceOf(dest) != 400 {
		t.Fatalf("expected dest balance 400, got %d", balanceOf(dest))
	}
}

func TestExecuteNonAllowlisted(cur realm, t *testing.T) {
	setup(cur, t, "dest-allow")
	other := testAddress("other")

	assertAborts(cur, t, "destination not allowlisted", func() {
		asAgent(cur)
		Execute(cross(cur), 100, other, "nowhere")
	})
}

func TestExecuteProposed(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-prop")
	beforeReceipts := receipt.Count()

	asAgent(cur)
	// 800 > threshold 500, delay 0: becomes a proposal, no funds move.
	executed, id := Execute(cross(cur), 800, dest, "big rebalance")
	if executed {
		t.Fatalf("expected a proposal, not immediate execution")
	}
	if balanceOf(dest) != 0 {
		t.Fatalf("expected dest balance 0 before execution, got %d", balanceOf(dest))
	}
	if receipt.Count() != beforeReceipts+1 {
		t.Fatalf("expected receipts %d, got %d", beforeReceipts+1, receipt.Count())
	}
	if receipt.Recent(1)[0].Action != "propose" {
		t.Fatalf("expected newest receipt to be a proposal")
	}

	asAgent(cur)
	ExecuteProposed(cross(cur), id, "execute big rebalance")
	if balanceOf(dest) != 800 {
		t.Fatalf("expected dest balance 800, got %d", balanceOf(dest))
	}
	if receipt.Count() != beforeReceipts+2 {
		t.Fatalf("expected receipts %d, got %d", beforeReceipts+2, receipt.Count())
	}
	if receipt.Recent(1)[0].Action != "execute-proposed" {
		t.Fatalf("expected newest receipt to be execute-proposed")
	}

	// Double execution is rejected.
	assertAborts(cur, t, "proposal already executed", func() {
		asAgent(cur)
		ExecuteProposed(cross(cur), id, "again")
	})
}

func TestExecuteProposedTimelock(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-lock")
	asOwner(cur)
	policy.SetThreshold(cross(cur), 500, 3600)

	asAgent(cur)
	_, id := Execute(cross(cur), 800, dest, "big rebalance")
	assertAborts(cur, t, "timelock not expired", func() {
		asAgent(cur)
		ExecuteProposed(cross(cur), id, "too early")
	})
}

func TestDeposit(cur realm, t *testing.T) {
	asUser(cur, "funder")
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 5000)))
	Deposit(cross(cur))

	// No coins attached: rejected.
	assertAborts(cur, t, "deposit must send ugnot", func() {
		asUser(cur, "funder")
		testing.SetOriginSend(chain.NewCoins())
		Deposit(cross(cur))
	})
}

func TestOwnerWithdraw(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-owner")
	beforeReceipts := receipt.Count()

	asOwner(cur)
	OwnerWithdraw(cross(cur), 250, dest, "owner payout")
	if balanceOf(dest) != 250 {
		t.Fatalf("expected dest balance 250, got %d", balanceOf(dest))
	}
	if receipt.Count() != beforeReceipts+1 {
		t.Fatalf("expected receipts %d, got %d", beforeReceipts+1, receipt.Count())
	}
	if receipt.Recent(1)[0].Action != "owner-withdraw" {
		t.Fatalf("expected newest receipt to be owner-withdraw")
	}

	assertAborts(cur, t, "only the owner", func() {
		asUser(cur, "mallory")
		OwnerWithdraw(cross(cur), 1, dest, "spoof")
	})
}

// Must run last: Pause is permanent by design and would break every
// later test in this package.
func TestPausedBlocksExecute(cur realm, t *testing.T) {
	dest := setup(cur, t, "dest-pause")
	asOwner(cur)
	policy.Pause(cross(cur))

	assertAborts(cur, t, "treasury is paused", func() {
		asAgent(cur)
		Execute(cross(cur), 100, dest, "too late")
	})
}
