// Package open_iface is an intentionally vulnerable WardScan benchmark realm
// demonstrating Class 3 open-interface spoofing, Class 4 missing crossing realm
// parameter on state mutation, and predictable block-based randomness.
// DO NOT USE IN PRODUCTION.
package open_iface

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"time"
)

// PriceFeed is an open interface that callers can spoof with arbitrary code.
type PriceFeed interface {
	LatestPrice() int64
}

var (
	feeBps     int64 = 30
	players    []address
	lastWinner address
	lastPayout int64
)

// VULNERABLE (WS-005): accepts untrusted open interfaces (banker.Banker without
// banker.IsCanonical and open PriceFeed) in an exported mutating function.
func ExecutePayout(cur realm, bk banker.Banker, feed PriceFeed, to address, units int64) {
	price := feed.LatestPrice()
	payout := units * price
	bk.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", payout)))
	lastPayout = payout
}

// VULNERABLE (WS-006): exported state-mutating function missing cur realm
// crossing parameter and caller authorization.
func SetTreasuryFee(bps int64) {
	feeBps = bps
}

// VULNERABLE (WS-010): unbounded slice growth without cap.
func JoinLottery(cur realm) {
	players = append(players, cur.Previous().Address())
}

// VULNERABLE (WS-009): predictable randomness derived from ChainHeight and time.
func PickWinner(cur realm) address {
	if len(players) == 0 {
		panic("no players")
	}
	seed := runtime.ChainHeight() + time.Now().Unix()
	idx := int(seed % int64(len(players)))
	lastWinner = players[idx]
	return lastWinner
}

func Render(path string) string {
	return "# WardBench: open_iface\n\n" +
		"Intentionally vulnerable benchmark realm demonstrating **Class 3** (open interface injection), **Class 4** (missing `cur realm` crossing on state mutation), and predictable block/time randomness.\n\n" +
		"- Fee (bps): `" + strconv.FormatInt(feeBps, 10) + "`\n" +
		"- Last payout: `" + strconv.FormatInt(lastPayout, 10) + "`\n" +
		"- Expected WardScan rules: `WS-004`, `WS-005`, `WS-006`, `WS-009`, `WS-010`\n"
}
