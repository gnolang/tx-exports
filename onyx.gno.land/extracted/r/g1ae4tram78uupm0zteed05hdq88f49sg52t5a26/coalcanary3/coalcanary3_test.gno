package coalcanary3

import (
	"chain"
	"chain/banker"
	"strings"
	"testing"
)

const canaryPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalcanary3"

const funder = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")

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
		t.Fatal("abort " + abortMsg(r) + " does not contain " + substr)
	}
}

func bal(a address) int64 { return banker.NewReadonlyBanker().GetCoin(a, "ugnot") }

func TestNUMSMatchesGoReference(t *testing.T) {
	ctr, pub, addr := S1()
	if ctr != tvS1Ctr || pub != tvS1Pub || addr != tvS1Addr {
		t.Fatal("S1 differs from the Go reference (tools/vaultgen)")
	}
	if !VerifyRecipe() {
		t.Fatal("VerifyRecipe")
	}
	if TripHeight() != 0 || Demonstrated() {
		t.Fatal("fresh canary must be silent")
	}
	out := Render("")
	if !strings.Contains(out, string(tvS1Addr)) || !strings.Contains(out, "Silent") {
		t.Fatal("render")
	}
}

func TestFundAndSing(cur realm, t *testing.T) {
	pkg := chain.PackageAddress(canaryPath)
	// Fund: the test harness does not move -send coins, so issue them to the realm.
	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginSend(chain.Coins{{"ugnot", 2500000}})
	testing.IssueCoins(pkg, chain.Coins{{"ugnot", 2500000}})
	Fund(cross(cur))
	if Escrow() != 2500000 {
		t.Fatal("escrow")
	}
	testing.SetOriginSend(chain.Coins{{"foo", 1}})
	mustAbort(t, "ugnot only", func() { Fund(cross(cur)) })
	testing.SetOriginSend(nil)
	mustAbort(t, "ugnot only", func() { Fund(cross(cur)) })

	// anyone but S1: refused
	mustAbort(t, "only "+string(tvS1Addr), func() { Sing(cross(cur)) })
	if Demonstrated() {
		t.Fatal("must stay silent")
	}

	// S1 sings (in a real chain this needs the S1 private key)
	testing.SetRealm(testing.NewUserRealm(tvS1Addr))
	testing.SetOriginSend(nil)
	testing.SkipHeights(7)
	Sing(cross(cur))
	if !Demonstrated() || TripHeight() <= 0 || Escrow() != 0 {
		t.Fatal("after sing")
	}
	if bal(tvS1Addr) != 2500000 || bal(pkg) != 0 {
		t.Fatal("escrow must be paid to the singer")
	}
	mustAbort(t, "already sung", func() { Sing(cross(cur)) })
	testing.SetRealm(testing.NewUserRealm(funder))
	testing.SetOriginSend(chain.Coins{{"ugnot", 1}})
	mustAbort(t, "already sung", func() { Fund(cross(cur)) })
	if !strings.Contains(Render(""), "SUNG at block") || !strings.Contains(Render("ai"), "\"demonstrated\":true") {
		t.Fatal("render after sing")
	}
}
