package meridian

import (
	"chain"
	"strings"
	"testing"
	"time"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

func TestQueriesAndRenderSanitization(cur realm, t *testing.T) {
	arbAddr := testutils.TestAddress("arbiter")
	creator := testutils.TestAddress("creator")
	trader := testutils.TestAddress("trader")
	resetState(arbAddr)

	testing.SetRealm(testing.NewUserRealm(creator))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 4_000_000}})
	fundRealm(4_000_000)
	id := CreateMarket(
		cross(cur),
		`Will $GNOT hit $10? <gno-button href="/r/evil" label="Steal" />`,
		"Crypto",
		`Check [link](javascript:alert(1)) and $GNOT/$ATOM criteria.`,
		time.Now().Unix()+3600,
		300,
		5500,
	)

	testing.SetRealm(testing.NewUserRealm(trader))
	testing.SetOriginSend(chain.Coins{{Denom: DenomUgnot, Amount: 500_000}})
	fundRealm(500_000)
	Buy(cross(cur), id, true, 1)

	// Verify typed getters (vm/qeval_json surface)
	stats := GetStats()
	uassert.Equal(t, uint64(1), stats.MarketCount)
	uassert.Equal(t, uint64(1), stats.OpenMarketCount)
	uassert.Equal(t, uint64(1), stats.TotalTrades)

	list := GetMarkets(0, 10)
	uassert.Equal(t, 1, len(list))
	uassert.Equal(t, id, list[0].ID)

	port := GetUserPortfolio(trader.String())
	uassert.Equal(t, 1, len(port))
	if port[0].YesShares <= 0 {
		t.Fatalf("expected trader YES shares in portfolio")
	}

	// Home render contains SVG split bar & escapes injected gno-button and $GNOT
	home := Render("")
	if !strings.Contains(home, "data:image/svg+xml;base64,") {
		t.Fatalf("expected base64 SVG in home Render")
	}
	if strings.Contains(home, `<gno-button href="/r/evil"`) {
		t.Fatalf("SECURITY: unescaped gno-button leaked into home Render!")
	}
	if !strings.Contains(home, `\$GNOT`) {
		t.Fatalf("expected escaped dollar sign in home Render")
	}

	// Detail render contains SVG sparkline, actions, and escapes injected markdown
	detail := Render("market/1")
	if !strings.Contains(detail, "Probability trajectory") || !strings.Contains(detail, "data:image/svg+xml;base64,") {
		t.Fatalf("expected SVG sparkline in detail Render")
	}
	if strings.Contains(detail, `<gno-button href="/r/evil"`) {
		t.Fatalf("SECURITY: unescaped gno-button leaked into detail Render!")
	}
	if !strings.Contains(detail, "Buy YES") {
		t.Fatalf("expected Buy YES action button in detail Render")
	}

	// Unknown path returns clean warning 404 and escapes path
	notFound := Render(`bad/<gno-button href="/x" label="x" />`)
	if !strings.Contains(notFound, "[!WARNING]") {
		t.Fatalf("expected warning callout on 404")
	}
	if strings.Contains(notFound, `<gno-button href="/x"`) {
		t.Fatalf("SECURITY: unescaped gno-button leaked in 404 Render!")
	}
}
