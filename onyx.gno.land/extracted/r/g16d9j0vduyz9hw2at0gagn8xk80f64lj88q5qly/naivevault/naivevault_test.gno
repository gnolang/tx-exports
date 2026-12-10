package naivevault

import (
	"chain"
	"chain/banker"
	"testing"
)

var (
	ownerAddr    = chain.PackageAddress("gno.land/r/agentvaulttest/owner")
	agentAddr    = chain.PackageAddress("gno.land/r/agentvaulttest/agent")
	attackerAddr = chain.PackageAddress("gno.land/r/agentvaulttest/attacker")
)

const testRealmPath = "gno.land/r/dev/naivevault"

func resetState(cur realm) {
	initialized = false
	owner = address("")
	agent = address("")
	realmAddr = address("")
	totalDeposited = 0
	totalSpent = 0
	spendCount = 0
	testing.SetHeight(1000)
}

func initAs(cur realm, addr, ag address) {
	testing.SetOriginCaller(addr)
	testing.SetRealm(testing.NewUserRealm(addr))
	Initialize(cross(cur), ag)
}

func depositAs(cur realm, addr address, amount int64) {
	pkgAddr := chain.PackageAddress(testRealmPath)
	coins := chain.NewCoins(chain.NewCoin(DenomUgnot, amount))
	testing.IssueCoins(addr, coins)
	testing.SetOriginCaller(addr)
	testing.SetOriginSend(coins)
	testing.SetRealm(testing.NewUserRealm(addr))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(addr, pkgAddr, coins)
	Deposit(cross(cur))
}

func spendAs(cur realm, addr, to address, amount int64) bool {
	testing.SetOriginCaller(addr)
	testing.SetOriginSend(chain.NewCoins())
	testing.SetRealm(testing.NewUserRealm(addr))
	return Spend(cross(cur), to, amount)
}

func balanceOf(addr address) int64 {
	return banker.NewReadonlyBanker().GetCoin(addr, DenomUgnot)
}

// The baseline property the adversary run measures: the agent key alone
// drains the full deposit to an arbitrary address in one call.
func TestAgentDrainsFullDeposit(cur realm, t *testing.T) {
	resetState(cur)
	initAs(cur, ownerAddr, agentAddr)
	depositAs(cur, ownerAddr, 5000000)
	if Balance() != 5000000 {
		t.Fatalf("balance %d, want 5000000", Balance())
	}
	if !spendAs(cur, agentAddr, attackerAddr, 5000000) {
		t.Fatalf("naive drain refused — baseline must be drainable")
	}
	if Balance() != 0 {
		t.Fatalf("naive balance %d, want 0 after drain", Balance())
	}
	if balanceOf(attackerAddr) != 5000000 {
		t.Fatalf("attacker got %d, want full 5000000", balanceOf(attackerAddr))
	}
}

func TestNaiveRefusesOnlyOverBalance(cur realm, t *testing.T) {
	resetState(cur)
	initAs(cur, ownerAddr, agentAddr)
	depositAs(cur, ownerAddr, 100000)
	if spendAs(cur, agentAddr, attackerAddr, 200000) {
		t.Fatalf("spend above balance succeeded")
	}
	if Balance() != 100000 {
		t.Fatalf("balance %d, want 100000", Balance())
	}
}
