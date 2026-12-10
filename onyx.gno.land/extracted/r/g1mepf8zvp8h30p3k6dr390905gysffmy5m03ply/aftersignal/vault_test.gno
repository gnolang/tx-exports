package aftersignal

import (
	"chain"
	"chain/banker"
	"crypto/bech32"
	"strings"
	"testing"
	"time"
)

// testAddress derives a deterministic valid g1 address from a short name.
func testAddress(name string) address {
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

func ugnot(amount int64) chain.Coins {
	return chain.NewCoins(chain.NewCoin(Denom, amount))
}

func realmAddr() address {
	return chain.PackageAddress("gno.land/r/g1mepf8zvp8h30p3k6dr390905gysffmy5m03ply/aftersignal")
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, Denom)
}

// asUser stages a direct EOA call from addr with an empty -send envelope.
// Helpers take cur and make the crossing call in the same frame shape the
// Gno testing harness expects.
func asUser(cur realm, addr address) {
	testing.SetOriginSend(nil)
	testing.SetRealm(testing.NewUserRealm(addr))
}

// depositAs mirrors `gnokey maketx call Deposit -send <amount>ugnot`:
// coins land in the realm bank and OriginSend reports them.
func depositAs(cur realm, addr address, amount int64) int64 {
	testing.IssueCoins(realmAddr(), ugnot(amount))
	testing.SetOriginSend(ugnot(amount))
	testing.SetRealm(testing.NewUserRealm(addr))
	bal := Deposit(cross(cur))
	testing.SetOriginSend(nil)
	return bal
}

func createAs(cur realm, owner, beneficiary address, interval, send int64) {
	if send > 0 {
		testing.IssueCoins(realmAddr(), ugnot(send))
		testing.SetOriginSend(ugnot(send))
	} else {
		testing.SetOriginSend(nil)
	}
	testing.SetRealm(testing.NewUserRealm(owner))
	CreateVault(cross(cur), beneficiary, interval)
	testing.SetOriginSend(nil)
}

func assertAborts(t *testing.T, msg string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatalf("expected abort %q, function did not abort", msg)
	}
	if got, ok := r.(string); !ok || got != msg {
		t.Fatalf("expected abort %q, got %v", msg, r)
	}
}

func TestCreateDepositHeartbeatWithdraw(cur realm, t *testing.T) {
	owner := testAddress("owner1")
	beneficiary := testAddress("beneficiary1")
	// Banker state resets per test while realm globals persist: re-seed the
	// realm bank to cover pre-existing ledger liabilities.
	if TotalHeld() > 0 {
		testing.IssueCoins(realmAddr(), ugnot(TotalHeld()))
	}
	createAs(cur, owner, beneficiary, 3600, 1000000)
	if bal := depositAs(cur, owner, 500000); bal != 1500000 {
		t.Fatalf("expected balance 1500000, got %d", bal)
	}
	// Age the heartbeat, then prove Heartbeat refreshes the deadline.
	vaults[owner].LastHeartbeat = time.Now().Unix() - 3500
	asUser(cur, owner)
	dl := Heartbeat(cross(cur))
	if dl <= time.Now().Unix()+3500 {
		t.Fatalf("heartbeat did not refresh deadline: %d", dl)
	}
	asUser(cur, owner)
	if bal := Withdraw(cross(cur), 400000); bal != 1100000 {
		t.Fatalf("expected balance 1100000 after withdraw, got %d", bal)
	}
	if got := balanceOf(owner); got != 400000 {
		t.Fatalf("owner bank balance expected 400000, got %d", got)
	}
	_, balance, _, _, _, _, exists := GetVault(owner)
	if !exists || balance != 1100000 {
		t.Fatalf("GetVault mismatch: exists=%v balance=%d", exists, balance)
	}
}

func TestReleaseAfterDeadlinePermissionless(cur realm, t *testing.T) {
	owner := testAddress("owner2")
	beneficiary := testAddress("beneficiary2")
	stranger := testAddress("stranger2")
	if TotalHeld() > 0 {
		testing.IssueCoins(realmAddr(), ugnot(TotalHeld()))
	}
	createAs(cur, owner, beneficiary, 60, 2000000)

	// Too early: release must abort.
	assertAborts(t, "deadline not reached: owner heartbeat still fresh", func() {
		asUser(cur, stranger)
		Release(cross(cur), owner)
	})

	// Owner goes silent past the deadline (test-only state edit).
	vaults[owner].LastHeartbeat = time.Now().Unix() - 61
	asUser(cur, stranger)
	paid := Release(cross(cur), owner)
	if paid != 2000000 {
		t.Fatalf("expected payout 2000000, got %d", paid)
	}
	if got := balanceOf(beneficiary); got != 2000000 {
		t.Fatalf("beneficiary bank balance expected 2000000, got %d", got)
	}
	_, balance, _, _, _, released, _ := GetVault(owner)
	if balance != 0 || !released {
		t.Fatalf("vault not emptied/released: balance=%d released=%v", balance, released)
	}
	// Second release on empty vault aborts.
	assertAborts(t, "vault is empty", func() {
		asUser(cur, stranger)
		Release(cross(cur), owner)
	})
}

func TestGuards(cur realm, t *testing.T) {
	owner := testAddress("owner3")
	beneficiary := testAddress("beneficiary3")
	if TotalHeld() > 0 {
		testing.IssueCoins(realmAddr(), ugnot(TotalHeld()))
	}
	// Beneficiary == owner rejected.
	assertAborts(t, "beneficiary must differ from owner", func() {
		createAs(cur, owner, owner, 3600, 0)
	})
	// Interval below minimum rejected.
	assertAborts(t, "interval out of range (60s .. ~10 years)", func() {
		createAs(cur, owner, beneficiary, 10, 0)
	})
	createAs(cur, owner, beneficiary, 3600, 100000)
	// Duplicate vault rejected.
	assertAborts(t, "vault already exists for caller", func() {
		createAs(cur, owner, beneficiary, 3600, 0)
	})
	// Over-withdraw rejected; a stranger has no vault to withdraw from.
	assertAborts(t, "insufficient vault balance", func() {
		asUser(cur, owner)
		Withdraw(cross(cur), 100001)
	})
	assertAborts(t, "no vault for caller/owner: call CreateVault first", func() {
		asUser(cur, testAddress("nobody3"))
		Heartbeat(cross(cur))
	})
	// SetBeneficiary / SetInterval happy path.
	newBeneficiary := testAddress("beneficiary3b")
	asUser(cur, owner)
	SetBeneficiary(cross(cur), newBeneficiary)
	asUser(cur, owner)
	SetInterval(cross(cur), 7200)
	ben, _, interval, _, _, _, _ := GetVault(owner)
	if ben != newBeneficiary || interval != 7200 {
		t.Fatalf("config update failed: ben=%s interval=%d", ben, interval)
	}
}

func TestRender(cur realm, t *testing.T) {
	owner := testAddress("owner4")
	beneficiary := testAddress("beneficiary4")
	if TotalHeld() > 0 {
		testing.IssueCoins(realmAddr(), ugnot(TotalHeld()))
	}
	createAs(cur, owner, beneficiary, 3600, 1234567)
	home := Render("")
	if !strings.Contains(home, "AfterSignal") || !strings.Contains(home, "Vaults:") {
		t.Fatalf("render home missing content: %q", home)
	}
	detail := Render(string(owner))
	if !strings.Contains(detail, string(beneficiary)) || !strings.Contains(detail, "1234567 ugnot") {
		t.Fatalf("render detail missing content: %q", detail)
	}
	if !strings.Contains(Render(string(testAddress("ghost4"))), "No vault") {
		t.Fatalf("render unknown owner should say No vault")
	}
}
