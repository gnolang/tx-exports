// Package leaky is a deliberately broken demo ledger: Burn lowers the
// recorded total but forgets to lower the holder's balance.
package leaky

var (
	Total    int64
	balances = map[address]int64{}
)

func Mint(cur realm, amt int64) {
	balances[cur.Previous().Address()] += amt
	Total += amt
}

// Burn has the bug: it never touches balances.
func Burn(cur realm, amt int64) {
	Total -= amt
}

func SumBalances() int64 {
	var s int64
	for _, v := range balances {
		s += v
	}
	return s
}

func Render(_ string) string { return "# leaky\nA deliberately broken ledger for the Canary demo." }
