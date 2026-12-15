package coaldrill3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"testing"
)

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func realmAddr() address { return chain.PackageAddress(realmPath) }

func chainCoins(denom string, amt int64) chain.Coins { return chain.Coins{{denom, amt}} }

// The harness gives every Test* function a fresh context (mock bank, block
// height) while realm state persists. begin/end carry the realm's own bank
// balance and the height from one test to the next, as a chain would.
var (
	bankModel   int64
	heightModel int64
)

func begin() {
	if heightModel > 0 {
		testing.SetHeight(heightModel)
	}
	if bankModel > 0 {
		testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", bankModel}})
	}
}

func end() {
	bankModel = bal(realmAddr())
	heightModel = runtime.ChainHeight()
}

// as sets the tx-level origin; each test also calls testing.SetRealm itself
// (it only affects the calling frame).
func as(who address) {
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
}

func asPaying(who address, amount int64) {
	as(who)
	testing.SetOriginSend(chain.Coins{{"ugnot", amount}})
	testing.IssueCoins(realmAddr(), chain.Coins{{"ugnot", amount}})
}
