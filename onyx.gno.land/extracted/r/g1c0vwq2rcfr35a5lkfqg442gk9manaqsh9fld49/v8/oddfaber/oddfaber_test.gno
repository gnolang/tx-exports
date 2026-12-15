package oddfaber

import (
	"strings"
	"testing"
	"time"
)

func TestMulDiv(t *testing.T) {
	if got := mulDiv(10, 100, 40); got != 25 {
		t.Fatalf("mulDiv(10,100,40)=%d want 25", got)
	}
	if got := mulDiv(30, 100, 40); got != 75 {
		t.Fatalf("mulDiv(30,100,40)=%d want 75", got)
	}
	if got := mulDiv(20, 100, 60); got != 33 {
		t.Fatalf("mulDiv(20,100,60)=%d want 33", got)
	}
	if got := mulDiv(1, 1, 0); got != 0 {
		t.Fatalf("mulDiv with zero divisor should be 0, got %d", got)
	}
}

func TestGnotStr(t *testing.T) {
	if got := gnotStr(0); got != "0" {
		t.Fatalf("gnotStr(0)=%q want 0", got)
	}
	if got := gnotStr(1_000_000); got != "1" {
		t.Fatalf("gnotStr(1000000)=%q want 1", got)
	}
	if got := gnotStr(1_500_000); got != "1.50" {
		t.Fatalf("gnotStr(1500000)=%q want 1.50", got)
	}
	if got := gnotStr(10_000); got != "0.01" {
		t.Fatalf("gnotStr(10000)=%q want 0.01", got)
	}
	if got := gnotStr(2_250_000); got != "2.25" {
		t.Fatalf("gnotStr(2250000)=%q want 2.25", got)
	}
}

func TestOddsStr(t *testing.T) {
	if got := oddsStr(40, 100); got != "2.50" {
		t.Fatalf("oddsStr(40,100)=%q want 2.50", got)
	}
	if got := oddsStr(100, 100); got != "1.00" {
		t.Fatalf("oddsStr(100,100)=%q want 1.00", got)
	}
	if got := oddsStr(0, 100); got != "-" {
		t.Fatalf("oddsStr(0,100)=%q want -", got)
	}
}

func TestSharePercents(t *testing.T) {
	yes, no := sharePercents(40, 60)
	if yes != 40 || no != 60 {
		t.Fatalf("sharePercents(40,60)=%d,%d want 40,60", yes, no)
	}
	yes, no = sharePercents(0, 0)
	if yes != 50 || no != 50 {
		t.Fatalf("sharePercents(0,0)=%d,%d want 50,50", yes, no)
	}
}

func TestStatusTransitions(t *testing.T) {
	open := &Market{CloseTime: time.Now().Add(time.Hour)}
	if got := open.status(); got != "Open" {
		t.Fatalf("open status=%q want Open", got)
	}

	closed := &Market{CloseTime: time.Now().Add(-time.Minute)}
	if got := closed.status(); got != "Closed, awaiting resolution" {
		t.Fatalf("closed status=%q", got)
	}

	stale := &Market{CloseTime: time.Now().Add(-2 * refundGrace)}
	if got := stale.status(); got != "Refund mode (unresolved)" {
		t.Fatalf("stale status=%q", got)
	}

	resolved := &Market{CloseTime: time.Now().Add(-time.Minute), Outcome: YesWon}
	if got := resolved.status(); got != "Resolved: YES" {
		t.Fatalf("resolved status=%q", got)
	}

	failed := &Market{CloseTime: time.Now().Add(-time.Minute), Outcome: NoWon}
	if got := failed.status(); got != "Resolved: NO" {
		t.Fatalf("failed status=%q", got)
	}
}

func TestMarketKey(t *testing.T) {
	if got := marketKey(1); got != "000000001" {
		t.Fatalf("marketKey(1)=%q", got)
	}
	if got := marketKey(123); got != "000000123" {
		t.Fatalf("marketKey(123)=%q", got)
	}
	if marketKey(2) >= marketKey(10) {
		t.Fatalf("marketKey must sort numerically: %q vs %q", marketKey(2), marketKey(10))
	}
}

func TestBaseURL(t *testing.T) {
	old := realmPath
	realmPath = "gno.land/r/localdev/oddfaber"
	if got := baseURL(); got != "/r/localdev/oddfaber" {
		t.Fatalf("baseURL()=%q", got)
	}
	if got := marketURL(7); got != "/r/localdev/oddfaber:7" {
		t.Fatalf("marketURL(7)=%q", got)
	}
	realmPath = old
}

func TestRenderResolvedBanner(t *testing.T) {
	m := &Market{
		ID:        2,
		Question:  "Will BTC close above 100k on Jan 1?",
		Creator:   address("g1c0vwq2rcfr35a5lkfqg442gk9manaqsh9fld49"),
		CloseTime: time.Now().Add(-time.Minute),
		Outcome:   YesWon,
		YesPool:   2_000_000,
		NoPool:    1_000_000,
	}
	out := m.render()
	if !strings.Contains(out, "Resolved: YES") {
		t.Fatalf("resolved render missing status: %q", out)
	}
	if !strings.Contains(out, "YES won") {
		t.Fatalf("resolved render missing winner banner: %q", out)
	}
	if !strings.Contains(out, "1.50 GNOT") {
		t.Fatalf("resolved render missing payout multiple: %q", out)
	}
	if strings.Contains(out, "Odds are live") {
		t.Fatalf("resolved render should not show live-odds blurb")
	}
}

func TestRenderHomeAnd404(t *testing.T) {
	home := Render("")
	if !strings.Contains(home, "# OddFaber") {
		t.Fatalf("home render missing title: %q", home)
	}
	if !strings.Contains(home, "Pari-mutuel") {
		t.Fatalf("home render missing blurb")
	}
	if got := Render("not-a-number"); !strings.Contains(got, "404") {
		t.Fatalf("invalid path should 404, got %q", got)
	}
	if got := Render("999999"); !strings.Contains(got, "404") {
		t.Fatalf("missing market should 404, got %q", got)
	}
}
