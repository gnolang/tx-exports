package demo

import (
	"strconv"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2"
)

var (
	admin    = address("g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj")
	reporter = testutils.TestAddress("reporter")
	user     = testutils.TestAddress("user")
)

func quote(source string, price int64) string {
	return source + "=" + strconv.FormatInt(price, 10) + "@" + strconv.FormatInt(time.Now().Unix(), 10)
}

func TestUseAcceptsAndRefuses(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(admin))
	oracle.AddReporter(cross(cur), reporter)
	testing.SetRealm(testing.NewUserRealm(reporter))
	oracle.Submit(cross(cur), "BTC/USD", quote("binance", 9000000000000)+","+quote("kraken", 9001000000000))
	oracle.Submit(cross(cur), "SOL/USD", quote("binance", 20000000000)+","+quote("kraken", 30000000000))

	testing.SetRealm(testing.NewUserRealm(user))
	if !Use(cross(cur), "BTC/USD") {
		t.Error("agreeing fresh sources: refused")
	}
	if Use(cross(cur), "SOL/USD") {
		t.Error("disagreeing sources: accepted")
	}
	if Use(cross(cur), "DOGE/USD") {
		t.Error("unknown asset: accepted")
	}
	out := Render("")
	for _, want := range []string{"| BTC/USD | 90005 | 100% | ✅ accepted |", "⛔ refused: sources disagree", "⛔ refused: unknown asset"} {
		if !strings.Contains(out, want) {
			t.Errorf("render lacks %q:\n%s", want, out)
		}
	}
	table := out[strings.Index(out, "|---|"):]
	if strings.Index(table, "DOGE/USD") > strings.Index(table, "BTC/USD") {
		t.Error("newest decision must come first")
	}
}

func TestHistoryIsBounded(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(user))
	for i := 0; i < keep+5; i++ {
		Use(cross(cur), "DOGE/USD")
	}
	if len(history) != keep {
		t.Fatalf("history = %d, want %d", len(history), keep)
	}
}

// TestPageLinksTheOracleItUses: the page must point at the oracle version
// this realm imports, not an older deploy.
func TestPageLinksTheOracleItUses(t *testing.T) {
	if out := Render(""); !strings.Contains(out, "](/r/g15ldecwnsnkxr4c7y9zzmetnrqt008ckj8myphj/oracle/v2)") {
		t.Errorf("page does not link oracle/v2:\n%s", out)
	}
}
