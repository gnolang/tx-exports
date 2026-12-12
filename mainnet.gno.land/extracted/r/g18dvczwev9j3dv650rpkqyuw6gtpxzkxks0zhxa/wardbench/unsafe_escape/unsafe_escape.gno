// Package unsafe_escape is an intentionally vulnerable WardScan benchmark realm
// demonstrating chain/runtime/unsafe bypass, unguarded SendCoins drain, and
// Checks-Effects-Interactions (CEI) violation. DO NOT USE IN PRODUCTION.
package unsafe_escape

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
)

var (
	deposits = make(map[address]int64)
	total    int64
)

// VULNERABLE (WS-001): relies on unsafe.OriginSend and unsafe.PreviousRealm
// without runtime.AssertOriginCall(), vulnerable to cross-realm MITM.
func Deposit(cur realm) {
	sent := unsafe.OriginSend()
	caller := unsafe.PreviousRealm().Address()
	amt := sent.AmountOf("ugnot")
	deposits[caller] += amt
	total += amt
}

// VULNERABLE (WS-004): unguarded SendCoins lets any caller drain realm funds.
func EmergencyDrain(cur realm, to address, amount int64) {
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// VULNERABLE (WS-008): sends coins before updating balances (CEI violation).
func Withdraw(cur realm, amount int64) {
	caller := cur.Previous().Address()
	if deposits[caller] < amount {
		panic("insufficient deposit")
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	deposits[caller] -= amount
	total -= amount
}

func Render(path string) string {
	return "# WardBench: unsafe_escape\n\n" +
		"Intentionally vulnerable benchmark realm demonstrating `chain/runtime/unsafe` import, unguarded `SendCoins`, and CEI violation.\n\n" +
		"- Recorded total deposits: `" + strconv.FormatInt(total, 10) + "` ugnot\n" +
		"- Expected WardScan rules: `WS-001`, `WS-004`, `WS-008`, `WS-011`\n"
}
