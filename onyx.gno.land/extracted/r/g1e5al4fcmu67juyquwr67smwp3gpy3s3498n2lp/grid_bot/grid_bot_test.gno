package grid_bot

import (
	"errors"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1e5al4fcmu67juyquwr67smwp3gpy3s3498n2lp/vaultmath"
)

var (
	testLeader   = testutils.TestAddress("grid_leader")
	testFollower = testutils.TestAddress("grid_follower")
	testAttacker = testutils.TestAddress("grid_attacker")
)

type mockPriceVenue struct {
	spotPriceE6 int64 // ugnot per 1_000_000 GNS
}

func (m *mockPriceVenue) Quote(tokenIn, tokenOut string, amountIn int64) (int64, error) {
	if amountIn <= 0 || m.spotPriceE6 <= 0 {
		return 0, errors.New("mockPriceVenue: invalid inputs")
	}
	if strings.Contains(tokenIn, "gns") || strings.Contains(tokenIn, "GNS") {
		return vaultmath.MulDivDown(amountIn, m.spotPriceE6, PriceScale), nil
	}
	return vaultmath.MulDivDown(amountIn, PriceScale, m.spotPriceE6), nil
}

func (m *mockPriceVenue) Swap(cur realm, tokenIn, tokenOut string, amountIn, minAmountOut int64, recipient address) (int64, error) {
	return m.Quote(tokenIn, tokenOut, amountIn)
}

type mockVaultBridge struct {
	venue       *mockPriceVenue
	id          uint64
	name        string
	leader      address
	operator    address
	opKind      string
	status      string
	wugnotBal   int64
	gnsBal      int64
	maxTradeBps int64
	trades      []bool
	amountsIn   []int64
}

func (m *mockVaultBridge) totalNav() int64 {
	gnsVal := int64(0)
	if m.gnsBal > 0 {
		q, _ := m.venue.Quote("gno.land/r/gnoswap/gns.GNS", "gno.land/r/gnoland/wugnot.wugnot", m.gnsBal)
		gnsVal = q
	}
	return m.wugnotBal + gnsVal
}

func (m *mockVaultBridge) GetVaultJSON(vaultID uint64) string {
	return ufmt.Sprintf(
		`{"id":%d,"name":%s,"leader":%s,"operator":%s,"operatorKind":%s,"baseToken":"gno.land/r/gnoland/wugnot.wugnot","quoteToken":"gno.land/r/gnoswap/gns.GNS","status":%s,"totalNav":%d,"wugnotBalance":%d,"gnsBalance":%d,"maxTradeBps":%d}`,
		m.id, jsonStr(m.name), jsonStr(m.leader.String()), jsonStr(m.operator.String()),
		jsonStr(m.opKind), jsonStr(m.status), m.totalNav(), m.wugnotBal, m.gnsBal, m.maxTradeBps,
	)
}

func (m *mockVaultBridge) ExecuteTrade(cur realm, vaultID uint64, zeroForOne bool, amountIn int64) int64 {
	if cur.Previous().Address() != botAddr {
		panic("vaults: expected caller to be grid_bot realm")
	}
	if m.status != "ACTIVE" {
		panic("vaults: vault not active")
	}
	if zeroForOne {
		out, _ := m.venue.Quote("gno.land/r/gnoland/wugnot.wugnot", "gno.land/r/gnoswap/gns.GNS", amountIn)
		m.wugnotBal -= amountIn
		m.gnsBal += out
		m.trades = append(m.trades, true)
		m.amountsIn = append(m.amountsIn, amountIn)
		return out
	}
	out, _ := m.venue.Quote("gno.land/r/gnoswap/gns.GNS", "gno.land/r/gnoland/wugnot.wugnot", amountIn)
	m.gnsBal -= amountIn
	m.wugnotBal += out
	m.trades = append(m.trades, false)
	m.amountsIn = append(m.amountsIn, amountIn)
	return out
}

func setupMockGridEnv(spotE6 int64) (*mockPriceVenue, *mockVaultBridge) {
	pv := &mockPriceVenue{spotPriceE6: spotE6}
	vb := &mockVaultBridge{
		venue:       pv,
		id:          1,
		name:        "Grid Alpha Vault",
		leader:      testLeader,
		operator:    botAddr,
		opKind:      "BOT",
		status:      "ACTIVE",
		wugnotBal:   10_000_000, // 10 wugnot
		gnsBal:      0,
		maxTradeBps: 3_000, // 30% max trade
	}
	priceVenue = pv
	activeVault = vb
	return pv, vb
}

func assertPanics(t *testing.T, label, substr string, fn func()) {
	t.Helper()
	r := revive(fn)
	if r == nil {
		t.Fatalf("%s: expected panic (%s), but succeeded", label, substr)
	}
	if substr != "" {
		msg := ""
		if s, ok := r.(string); ok {
			msg = s
		} else if err, ok := r.(error); ok {
			msg = err.Error()
		}
		if !strings.Contains(msg, substr) {
			t.Fatalf("%s: expected panic containing %q, got %v", label, substr, r)
		}
	}
}

func TestGridLifecycleBuyDipAndSellRally(cur realm, t *testing.T) {
	pv, vb := setupMockGridEnv(250_000) // 0.25 GNOT/GNS

	// Grid band [0.20 .. 0.32], 6 intervals -> rungs 0.20, 0.22, 0.24, 0.26, 0.28, 0.30, 0.32
	testing.SetRealm(testing.NewUserRealm(testLeader))
	ConfigureGrid(cross(cur), 1, 200_000, 320_000, 6, 1_500_000, 2)

	g := mustGetGrid(1)
	if g.NextBuyLevel != 2 || g.NextSellLevel != 3 {
		t.Fatalf("unexpected initial bracket at 0.25: buy=%d sell=%d", g.NextBuyLevel, g.NextSellLevel)
	}

	// Flat spot inside bracket -> Step must reject
	testing.SetRealm(testing.NewUserRealm(testFollower))
	assertPanics(t, "step inside band", "inside active grid band", func() {
		Step(cross(cur), 1)
	})

	// Price dips to 0.238 (below L2 = 0.240) -> permissionless Step buys GNS
	pv.spotPriceE6 = 238_000
	inBuy, outBuy := Step(cross(cur), 1)
	if inBuy != 1_500_000 || outBuy <= 0 {
		t.Fatalf("expected 1_500_000 wugnot buy, got in=%d out=%d", inBuy, outBuy)
	}
	if g.NextBuyLevel != 1 || g.NextSellLevel != 3 || g.TotalFills != 1 {
		t.Fatalf("unexpected post-buy bracket: buy=%d sell=%d fills=%d", g.NextBuyLevel, g.NextSellLevel, g.TotalFills)
	}

	// Cooldown prevents immediate step even if price rallies
	pv.spotPriceE6 = 262_000
	assertPanics(t, "cooldown active", "cooldown active", func() {
		Step(cross(cur), 1)
	})

	// Advance 3 blocks past cooldown=2 -> Sell triggers at L3 = 0.260
	testing.SkipHeights(3)
	inSell, outSell := Step(cross(cur), 1)
	if inSell <= 0 || outSell <= 0 || len(vb.trades) != 2 || vb.trades[1] != false {
		t.Fatalf("expected sell on rally, trades=%v", vb.trades)
	}
	if g.NextBuyLevel != 2 || g.NextSellLevel != 4 || g.TotalFills != 2 {
		t.Fatalf("unexpected post-sell bracket: buy=%d sell=%d fills=%d", g.NextBuyLevel, g.NextSellLevel, g.TotalFills)
	}
}

func TestGridSecurityAccessControlAndJSONInjection(cur realm, t *testing.T) {
	pv, vb := setupMockGridEnv(250_000)

	// Attempt leader spoofing inside Vault Name JSON string
	vb.name = `Hacked","leader":"` + testAttacker.String() + `","operator":"` + testAttacker.String()

	testing.SetRealm(testing.NewUserRealm(testAttacker))
	assertPanics(t, "spoofed leader rejected", "vault leader only", func() {
		ConfigureGrid(cross(cur), 1, 200_000, 320_000, 6, 1_000_000, 0)
	})

	// True leader succeeds even with quotes in vault name
	testing.SetRealm(testing.NewUserRealm(testLeader))
	ConfigureGrid(cross(cur), 1, 200_000, 320_000, 6, 1_000_000, 0)

	// Non-leader cannot pause/resume grid
	testing.SetRealm(testing.NewUserRealm(testAttacker))
	assertPanics(t, "attacker SetGridActive rejected", "vault leader only", func() {
		SetGridActive(cross(cur), 1, false)
	})

	// Paused grid blocks Step
	testing.SetRealm(testing.NewUserRealm(testLeader))
	SetGridActive(cross(cur), 1, false)
	pv.spotPriceE6 = 235_000
	assertPanics(t, "paused grid rejected", "grid strategy is paused", func() {
		Step(cross(cur), 1)
	})
	SetGridActive(cross(cur), 1, true)

	// Vault stopped by drawdown guard blocks Step
	vb.status = "STOPPED_DRAWDOWN"
	assertPanics(t, "stopped vault rejected", "vault is STOPPED_DRAWDOWN", func() {
		Step(cross(cur), 1)
	})
	vb.status = "ACTIVE"

	// Non-delegated vault (HUMAN operator) blocks Step
	vb.opKind = "HUMAN"
	vb.operator = testLeader
	assertPanics(t, "non-delegated vault rejected", "not delegated", func() {
		Step(cross(cur), 1)
	})
}

func TestGridMaxTradeCapAndRenderOutput(cur realm, t *testing.T) {
	pv, vb := setupMockGridEnv(250_000)
	vb.maxTradeBps = 2_000 // 20% of 10 GNOT = 2.0 GNOT max (95% headroom = 1.9 GNOT)

	testing.SetRealm(testing.NewUserRealm(testLeader))
	ConfigureGrid(cross(cur), 1, 200_000, 320_000, 6, 4_000_000, 0) // desires 4 GNOT

	pv.spotPriceE6 = 215_000 // deep dip across L2 & L1 -> capped safely below 20%
	inAmt, _ := Step(cross(cur), 1)
	if inAmt != 1_900_000 {
		t.Fatalf("expected risk-capped buy 1_900_000, got %d", inAmt)
	}
	if mustGetGrid(1).LastFilledLevel != 1 {
		t.Fatalf("expected multi-rung jump to L1, got L%d", mustGetGrid(1).LastFilledLevel)
	}

	jsonOut := GetGridJSON(1)
	if !strings.Contains(jsonOut, `"configured":true`) || !strings.Contains(jsonOut, `"fills":[`) {
		t.Fatalf("unexpected GetGridJSON: %s", jsonOut)
	}
	listOut := GetGridsJSON()
	if !strings.HasPrefix(listOut, "[") || !strings.Contains(listOut, `"vaultId":1`) {
		t.Fatalf("unexpected GetGridsJSON: %s", listOut)
	}
	rootMD := Render("")
	if !strings.Contains(rootMD, "Autonomous On-Chain Grid Bot") || !strings.Contains(rootMD, "L1") && !strings.Contains(rootMD, "| #1") && !strings.Contains(rootMD, ":vault/1") {
		t.Fatalf("unexpected Render root markdown:\n%s", rootMD)
	}
	detailMD := Render("vault/1")
	if !strings.Contains(detailMD, "Recent Grid Fills") || !strings.Contains(detailMD, "BUY GNS") {
		t.Fatalf("unexpected Render detail markdown:\n%s", detailMD)
	}
}
