// Package impersonate is an intentionally vulnerable WardScan benchmark realm
// demonstrating Class 1a/1b realm-capability leakage and Class 2 explicit
// caller-address impersonation. DO NOT USE IN PRODUCTION.
package impersonate

import "strconv"

var (
	balances   = make(map[address]int64)
	cachedPrev any
	admin      = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
)

func init() {
	balances[admin] = 10000
}

// VULNERABLE (WS-003, WS-011): trusts caller-supplied address parameter instead
// of cur.Previous().Address(), allowing any user to impersonate any account.
func TransferFor(cur realm, caller address, to address, amount int64) {
	if balances[caller] < amount {
		panic("insufficient balance")
	}
	balances[caller] -= amount
	balances[to] += amount
}

// VULNERABLE (WS-002): leaks live cur realm capability to an arbitrary callback
// and caches cur.Previous() in package-level state.
func DelegateAction(cur realm, hook func(realm)) {
	cachedPrev = cur.Previous()
	if hook != nil {
		hook(cur)
	}
}

func BalanceOf(addr address) int64 {
	return balances[addr]
}

func Render(path string) string {
	return "# WardBench: impersonate\n\n" +
		"Intentionally vulnerable benchmark realm demonstrating **Class 1a/1b** (`cur` leakage / `Previous()` caching) and **Class 2** (explicit `caller address` impersonation).\n\n" +
		"- Admin balance: `" + strconv.FormatInt(balances[admin], 10) + "`\n" +
		"- Expected WardScan rules: `WS-002`, `WS-003`, `WS-011`, `WS-012`\n"
}
