package coalvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
)

// Test addresses with no key relation to the vectors (bech32 of "name____...").
const (
	alice   = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob     = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	carol   = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94")
	relayer = address("g1wfjkcctev4e97h6lta047h6lta047h6lyh98u9")
	fresh   = address("g1veex2umgta047h6lta047h6lta047h6lthkk3k")
)

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func realmAddr() address { return chain.PackageAddress(realmPath) }

func chainCoins(denom string, amt int64) chain.Coins { return chain.Coins{{denom, amt}} }

func abortMsg(r any) string {
	switch x := r.(type) {
	case string:
		return x
	case error:
		return x.Error()
	}
	return "?"
}

func mustAbort(t *testing.T, substr string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatal("expected abort containing: " + substr)
	}
	if !strings.Contains(abortMsg(r), substr) {
		t.Fatal("abort: " + abortMsg(r) + " | want: " + substr)
	}
}

func hx(b []byte) string { return hex.EncodeToString(b) }

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func fill32(c byte) string {
	b := make([]byte, 32)
	for i := range b {
		b[i] = c
	}
	return hx(b)
}

func commitHex(addr address, shaHex, kecHex, saltHex, pubHex, chainHex string) string {
	return hx(sealcore.CommitHashXpub(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), sealcore.XpubDigest(unhex(pubHex), unhex(chainHex))))
}

// The harness gives every Test* function a fresh context (mock bank, block
// height) while realm state persists. begin/end carry the realm's own bank
// balance and the height from one test to the next, as a chain would. end
// also checks the accounting invariant after every test: the bank covers every
// liability, and the aggregates match a full recomputation.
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
	if err := core.CheckInvariants(); err != nil {
		panic("accounting invariant: " + err.Error())
	}
	if bankModel < core.Totals().Liabilities {
		panic("bank " + itoa(bankModel) + " < liabilities " + itoa(core.Totals().Liabilities))
	}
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
