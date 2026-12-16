package oracle

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/quality/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
)

var (
	adminAddr = address("g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj")
	alice     = testutils.TestAddress("alice") // reporter
	bob       = testutils.TestAddress("bob")   // reporter
	mallory   = testutils.TestAddress("mallory")
	carol     = testutils.TestAddress("carol") // reporter whose feed goes off-market
)

// quote builds one "source=price@time" item, age seconds old.
func quote(source string, price, age int64) string {
	return source + "=" + strconv.FormatInt(price, 10) + "@" + strconv.FormatInt(time.Now().Unix()-age, 10)
}

// panics runs fn and returns its abort message, or "" when it did not abort.
// A panic that crosses the realm boundary aborts; revive catches it in tests.
func panics(fn func()) string {
	if r := revive(fn); r != nil {
		return r.(string)
	}
	return ""
}

func setup(cur realm) {
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddReporter(cross(cur), alice)
	AddReporter(cross(cur), bob)
}

func reset() {
	reporters = avl.Tree{}
	feeds = avl.Tree{}
	rules = quality.DefaultConfig()
}

func TestSubmitAndGetPrice(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 1)+","+quote("kraken", 9001000000000, 2))
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "BTC/USD", quote("coinbase", 9002000000000, 1))

	price, _, confidence, ok := GetPrice("BTC/USD")
	if price != 9001000000000 || !ok || confidence < 90 {
		t.Fatalf("GetPrice = %d, %d, %v; want median 9001000000000, ok, confidence >= 90", price, confidence, ok)
	}
}

func TestSubmitDenied(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(mallory))
	msg := panics(func() { Submit(cross(cur), "BTC/USD", quote("binance", 1, 0)) })
	if msg != "oracle: caller is not a reporter" {
		t.Fatalf("non-reporter submit: panic %q", msg)
	}
}

func TestSubmitRejectsBadInput(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	future := "binance=1@" + strconv.FormatInt(time.Now().Unix()+3600, 10)
	tests := map[string]string{
		"btc/usd|" + quote("binance", 1, 0):                "oracle: asset must look like BTC/USD",
		"BTCUSD|" + quote("binance", 1, 0):                 "oracle: asset must look like BTC/USD",
		"BTC/USD|":                                         "oracle: between 1 and 8 quotes per call",
		"BTC/USD|binance=abc@1":                            `oracle: bad quote "binance=abc@1"`,
		"BTC/USD|Binance=1@1":                              `oracle: bad quote "Binance=1@1"`,
		"BTC/USD|binance=-1@1":                             `oracle: bad quote "binance=-1@1"`,
		"BTC/USD|" + future:                                "oracle: quote time is in the future: " + strconv.Quote(future),
		"BTC/USD|" + strings.Repeat("a=1@1,", 8) + "a=1@1": "oracle: between 1 and 8 quotes per call",
	}
	for in, want := range tests {
		asset, quotes, _ := strings.Cut(in, "|")
		if got := panics(func() { Submit(cross(cur), asset, quotes) }); got != want {
			t.Errorf("Submit(%q, %q): panic %q, want %q", asset, quotes, got, want)
		}
	}
}

func TestOlderQuoteDoesNotReplaceNewer(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "ETH/USD", quote("binance", 300000000000, 1))
	Submit(cross(cur), "ETH/USD", quote("binance", 100000000000, 5))
	if r := Check("ETH/USD"); r.Price != 300000000000 || r.Total != 1 {
		t.Fatalf("after an older quote: %+v", r)
	}
}

func TestStaleAndDisagreeingPricesAreNotOK(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 200)+","+quote("kraken", 9000000000000, 200))
	if r := Check("BTC/USD"); r.OK || r.Reason != "no fresh quotes" {
		t.Errorf("stale: %+v", r)
	}
	Submit(cross(cur), "SOL/USD", quote("binance", 20000000000, 1)+","+quote("kraken", 30000000000, 1))
	if r := Check("SOL/USD"); r.OK || r.Reason != "sources disagree" {
		t.Errorf("disagreeing: %+v", r)
	}
	if r := Check("DOGE/USD"); r.OK || r.Reason != "unknown asset" {
		t.Errorf("unknown: %+v", r)
	}
}

func TestOffMarketSourceIsLeftOutThenEarnsItsPlaceBack(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	AddReporter(cross(cur), carol)
	if r := round(cur, 9500000000000); r.OK || r.Reason != "sources disagree" {
		t.Fatalf("first off-market round: %+v; want sources disagree", r)
	}
	round(cur, 9500000000000)
	if r := round(cur, 9500000000000); !r.OK || r.Fresh != 2 || r.Price != 9000500000000 {
		t.Fatalf("after three misses: %+v; want OK from the two agreeing sources", r)
	}
	if r := round(cur, 9000500000000); !r.OK || r.Fresh != 3 {
		t.Fatalf("carol back on the market: %+v; want all three counted again", r)
	}
	if out := Render(""); !strings.Contains(out, "/bad | 90005 | 0s | 57%") {
		t.Errorf("render lacks carol's trust:\n%s", out)
	}
}

// round: alice and bob quote the market, carol quotes carolPrice.
// Each round is a new block, so the quotes are newer than the last ones.
func round(cur realm, carolPrice int64) quality.Result {
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 0))
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "BTC/USD", quote("kraken", 9001000000000, 0))
	testing.SetRealm(testing.NewUserRealm(carol))
	Submit(cross(cur), "BTC/USD", quote("bad", carolPrice, 0))
	return Check("BTC/USD")
}

func TestReporterHealthOnThePage(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 0))
	testing.SkipHeights(1)
	Submit(cross(cur), "ETH/USD", quote("binance", 300000000000, 0))
	out := Render("")
	for _, want := range []string{
		"| Reporter | Last submit | Submits |",
		"| `" + alice.String() + "` | 0s ago | 2 |",
		"| `" + bob.String() + "` | never | 0 |",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("render lacks %q:\n%s", want, out)
		}
	}
}

func TestRemoveReporterDropsItsQuotes(cur realm, t *testing.T) {
	reset()
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 1))
	testing.SetRealm(testing.NewUserRealm(bob))
	Submit(cross(cur), "BTC/USD", quote("kraken", 9000000000000, 1))

	testing.SetRealm(testing.NewUserRealm(adminAddr))
	RemoveReporter(cross(cur), alice)
	if r := Check("BTC/USD"); r.Total != 1 || r.OK {
		t.Fatalf("after removing alice: %+v; want only bob's quote, not OK with 1 source", r)
	}
	if strings.Contains(Reporters(), alice.String()) {
		t.Fatalf("alice still listed: %s", Reporters())
	}
}

func TestAdminOnly(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(mallory))
	want := "oracle: caller is not the admin"
	for name, fn := range map[string]func(){
		"AddReporter":    func() { AddReporter(cross(cur), mallory) },
		"RemoveReporter": func() { RemoveReporter(cross(cur), alice) },
		"SetRules":       func() { SetRules(cross(cur), 600, 10000, 1) },
	} {
		if got := panics(fn); got != want {
			t.Errorf("%s by mallory: panic %q, want %q", name, got, want)
		}
	}
	if got := panics(func() { TransferAdmin(cross(cur), mallory) }); got == "" || Admin() != adminAddr.String() {
		t.Errorf("TransferAdmin by mallory: panic %q, admin %s", got, Admin())
	}
}

func TestSetRulesValidates(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	if got := panics(func() { SetRules(cross(cur), 0, 100, 2) }); got != "oracle: max age must be positive" {
		t.Errorf("invalid rules: panic %q", got)
	}
	SetRules(cross(cur), 120, 50, 3)
	if rules.MaxAge != 120 || rules.MaxSpreadBps != 50 || rules.MinSources != 3 {
		t.Errorf("rules = %+v", rules)
	}
}

func TestTransferAdmin(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(adminAddr))
	TransferAdmin(cross(cur), bob)
	if Admin() != bob.String() {
		t.Fatalf("admin = %s, want bob", Admin())
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	TransferAdmin(cross(cur), adminAddr) // hand it back for the other tests
}

func TestBps(t *testing.T) {
	for in, want := range map[int64]string{0: "0.00%", 9: "0.09%", 96: "0.96%", 100: "1.00%", 12345: "123.45%"} {
		if got := bps(in); got != want {
			t.Errorf("bps(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestFormatPrice(t *testing.T) {
	for in, want := range map[int64]string{
		9001000000000: "90010",
		5951289000000: "59512.89",
		1:             "0.00000001",
		0:             "0",
	} {
		if got := FormatPrice(in); got != want {
			t.Errorf("FormatPrice(%d) = %q, want %q", in, got, want)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "_No prices yet._") {
		t.Errorf("empty render:\n%s", Render(""))
	}
	setup(cur)
	testing.SetRealm(testing.NewUserRealm(alice))
	Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000, 1)+","+quote("kraken", 9000000000000, 1))
	out := Render("")
	for _, want := range []string{"| BTC/USD | 90000 | 100% | 2/2 | 0.00% | OK |", "/binance | 90000 | 1s | 100%", "/kraken", alice.String()} {
		if !strings.Contains(out, want) {
			t.Errorf("render lacks %q:\n%s", want, out)
		}
	}
}

// A developer landing on the page should be able to use the oracle without
// reading the source: the import path, the call and what confidence means.
func TestRenderTellsHowToUseIt(t *testing.T) {
	reset()
	out := Render("")
	for _, want := range []string{
		"## Use it in your realm",
		`import "gno.land/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2"`,
		`price, at, confidence, ok := oracle.GetPrice("BTC/USD")`,
		"if !ok || confidence < 80",
		"8 decimals",
		"## What confidence means",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("render lacks %q:\n%s", want, out)
		}
	}
}
