package cribb

import (
	"chain"
	"chain/runtime"
	"strings"
	"testing"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// STAGE B tests: read-only views and the primitive-argument CreateMarket.

// ---- a minimal strict JSON well-formedness checker (the views must be JSON) ----

type jp struct {
	s string
	i int
}

func (p *jp) ws() {
	for p.i < len(p.s) && (p.s[p.i] == ' ' || p.s[p.i] == '\n') {
		p.i++
	}
}

func (p *jp) value() bool {
	p.ws()
	if p.i >= len(p.s) {
		return false
	}
	switch c := p.s[p.i]; {
	case c == '{':
		p.i++
		p.ws()
		if p.i < len(p.s) && p.s[p.i] == '}' {
			p.i++
			return true
		}
		for {
			p.ws()
			if !p.str() {
				return false
			}
			p.ws()
			if p.i >= len(p.s) || p.s[p.i] != ':' {
				return false
			}
			p.i++
			if !p.value() {
				return false
			}
			p.ws()
			if p.i >= len(p.s) {
				return false
			}
			if p.s[p.i] == ',' {
				p.i++
				continue
			}
			if p.s[p.i] == '}' {
				p.i++
				return true
			}
			return false
		}
	case c == '[':
		p.i++
		p.ws()
		if p.i < len(p.s) && p.s[p.i] == ']' {
			p.i++
			return true
		}
		for {
			if !p.value() {
				return false
			}
			p.ws()
			if p.i >= len(p.s) {
				return false
			}
			if p.s[p.i] == ',' {
				p.i++
				continue
			}
			if p.s[p.i] == ']' {
				p.i++
				return true
			}
			return false
		}
	case c == '"':
		return p.str()
	case strings.HasPrefix(p.s[p.i:], "true"):
		p.i += 4
		return true
	case strings.HasPrefix(p.s[p.i:], "false"):
		p.i += 5
		return true
	case strings.HasPrefix(p.s[p.i:], "null"):
		p.i += 4
		return true
	}
	return false
}

func (p *jp) str() bool {
	if p.i >= len(p.s) || p.s[p.i] != '"' {
		return false
	}
	p.i++
	for p.i < len(p.s) {
		c := p.s[p.i]
		if c < 0x20 {
			return false
		}
		if c == '\\' {
			p.i += 2
			continue
		}
		if c == '"' {
			p.i++
			return true
		}
		p.i++
	}
	return false
}

func validJSON(s string) bool {
	p := &jp{s: s}
	return p.value() && func() bool { p.ws(); return p.i == len(s) }()
}

func wantHas(t *testing.T, label, s, sub string) {
	t.Helper()
	if !strings.Contains(s, sub) {
		t.Fatalf("%s: %q not found in %s", label, sub, s)
	}
}

func TestJSONHelpers(t *testing.T) {
	wantTrue(t, "checker accepts object", validJSON(`{"a":"1","b":[`[:0]+`{"c":null}`))
	wantTrue(t, "checker rejects trailing comma", !validJSON(`{"a":"1",}`))
	wantTrue(t, "checker accepts arrays", validJSON(`{"a":[{"b":"1"},{"c":null}],"d":[]}`))
	wantTrue(t, "checker rejects a broken array", !validJSON(`{"a":[1,]}`) && !validJSON(`{"a":[}`))
	wantTrue(t, "checker rejects raw newline in string", !validJSON("{\"a\":\"x\ny\"}"))
	wantTrue(t, "jq escapes quote and backslash", jq("a\"b\\c") == `"a\"b\\c"`)
	wantTrue(t, "jq neutralises control chars", validJSON("{"+jf("k", jq("x\ny"))+"}"))
	wantTrue(t, "jn is a quoted decimal", jn(18_446_744_073_709_551_615) == `"18446744073709551615"`)
}

func TestViewsMarketAndPositionMatchEngine(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	gOpenLoan(cross(cur), w)
	borrower, lender := gAddr("borrower"), gAddr("lender")
	h := uint64(runtime.ChainHeight())

	ms, _ := eng.getMarket(w.id)
	before := w.snapView()

	mj := MarketJSON(w.id, h)
	wantTrue(t, "market JSON is valid JSON", validJSON(mj))
	wantHas(t, "id", mj, `"id":"1"`)
	wantHas(t, "token", mj, `"tokenPath":"`+keyCTK+`"`)
	wantHas(t, "supply", mj, `"totalSupplyAssets":"`+u64s(ms.M.TotalSupplyAssets)+`"`)
	wantHas(t, "borrow", mj, `"totalBorrowAssets":"`+u64s(ms.M.TotalBorrowAssets)+`"`)
	wantHas(t, "collateral", mj, `"totalCollateral":"100000000"`)
	wantHas(t, "ltv", mj, `"ltvBps":"7000"`)
	wantHas(t, "decimals", mj, `"collateralDecimals":"6"`)
	wantHas(t, "price", mj, `"price":"`+u64s(p0)+`"`)
	wantHas(t, "oracle usable", mj, `"usable":true`)
	wantHas(t, "fresh quorum", mj, `"freshReporters":"3"`)

	// asOfHeight 0: stored values, price usability unknown (null)
	mj0 := MarketJSON(w.id, 0)
	wantTrue(t, "asOf 0 valid JSON", validJSON(mj0))
	wantHas(t, "asOf0 usable null", mj0, `"usable":null`)
	wantHas(t, "asOf0 not accrued", mj0, `"accrued":false`)

	pj := PositionJSON(w.id, borrower, h)
	wantTrue(t, "position JSON valid", validJSON(pj))
	pos := eng.getPos(w.id, borrower)
	wantHas(t, "collateral", pj, `"collateral":"100000000"`)
	wantHas(t, "borrow shares", pj, `"borrowShares":"`+u64s(pos.BorrowShares)+`"`)
	m, _ := marketAsOf(ms, h)
	debt, _ := positionDebt(m, pos.BorrowShares)
	wantHas(t, "debt", pj, `"debtAssets":"`+u64s(debt)+`"`)
	hf, err := pcribb.HealthFactor(ms.InitialConfig, pos.CollateralAmount, debt, p0)
	wantTrue(t, "hf computable", err == nil)
	wantHas(t, "health factor", pj, `"healthFactorWad":"`+u64s(hf)+`"`)
	wantHas(t, "healthy", pj, `"liquidatable":false`)
	wantHas(t, "price usable", pj, `"priceUsable":true`)

	lj := PositionJSON(w.id, lender, h)
	wantTrue(t, "lender JSON valid", validJSON(lj))
	wantHas(t, "lender has no debt", lj, `"debtAssets":"0"`)
	wantHas(t, "lender hf of a debt-free account", lj, `"healthFactorWad":"`+u64s(pcribb.MaxHealthFactor)+`"`)

	// an account with no position at all
	nj := PositionJSON(w.id, gAddr("nobody"), h)
	wantTrue(t, "empty position valid", validJSON(nj))
	wantHas(t, "zero collateral", nj, `"collateral":"0"`)

	// after a price drop the borrower is liquidatable and the view says so
	gPrice(cross(cur), w, 1_700_000_000_000)
	h2 := uint64(runtime.ChainHeight())
	pj2 := PositionJSON(w.id, borrower, h2)
	wantHas(t, "liquidatable after drop", pj2, `"liquidatable":true`)
	wantTrue(t, "max repay present", !strings.Contains(pj2, `"liquidationMaxRepay":null`))

	// unknown market panics with the engine's error; the views never wrote anything
	wantLocalPanic(t, "unknown market", func() { MarketJSON(99, 0) }, string(ErrUnknownMarket))
	wantLocalPanic(t, "unknown market position", func() { PositionJSON(99, borrower, 0) }, string(ErrUnknownMarket))
	wantU(t, "market count", MarketCount(), 1)
	after := w.snapView()
	if before != after {
		// price submission above legitimately changed the market; compare only market totals
		if before.supply != after.supply || before.borrow != after.borrow || before.collateral != after.collateral || before.cash != after.cash {
			t.Fatalf("views changed accounting")
		}
	}
}

type viewSnap struct{ supply, borrow, collateral, cash, totalCash uint64 }

func (w *gWorld) snapView() viewSnap {
	ms, _ := eng.getMarket(w.id)
	return viewSnap{ms.M.TotalSupplyAssets, ms.M.TotalBorrowAssets, ms.TotalCollateral, ms.Cash, eng.totalCash}
}

func TestViewsAreStateNeutral(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	gOpenLoan(cross(cur), w)
	h := uint64(runtime.ChainHeight()) + 5_000 // far in the future: forces accrual in the view only
	ms0, _ := eng.getMarket(w.id)
	for i := 0; i < 3; i++ {
		_ = MarketJSON(w.id, h)
		_ = PositionJSON(w.id, gAddr("borrower"), h)
		_ = PreviewSupplyShares(w.id, 1_000_000, h)
		_ = PreviewBorrowShares(w.id, 1_000_000, h)
	}
	ms1, _ := eng.getMarket(w.id)
	if ms0 != ms1 {
		t.Fatalf("a view changed stored market state")
	}
	wantTrue(t, "view shows accrual when asked for a later height", strings.Contains(MarketJSON(w.id, h), `"accrued":true`))
	wantTrue(t, "stored last accrual unchanged", ms1.M.LastAccrualHeight == ms0.M.LastAccrualHeight)
}

// The previews must equal what the real entry points compute.
func TestPreviewsEqualEngineResults(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	gOpenLoan(cross(cur), w)
	l2 := gAddr("lender2")
	b2 := gAddr("borrower2")
	noCoins()
	fxFaucet(cross(cur), userR(b2), b2, 90_000_000)
	fxApprove(cross(cur), userR(b2), w.self, 90_000_000)
	xDepositCollateralProd(cross(cur), userR(b2), w.id, 90_000_000)

	// Let interest accrue so the share price is no longer an exact integer ratio
	// (with exact ratios, rounding up and down coincide and a wrong conversion
	// would go unnoticed). Prices stay fresh: 400 < MaxPriceAgeBlocks (1000).
	testing.SkipHeights(400)

	// Odd amounts on a non-trivial share price, several rounds: a preview that
	// used the wrong conversion or rounding would differ from the entry point.
	for _, amt := range []uint64{250_000_001, 77_777_777, 1_234_567, 999_999_937} {
		h := uint64(runtime.ChainHeight())
		prev := PreviewSupplyShares(w.id, amt, h)
		w.attach(int64(amt))
		got := xSupply(cross(cur), userR(l2), w.id, 0)
		wantU(t, "supply preview == Supply", prev, got)
	}
	for _, amt := range []uint64{100_000_003, 33_333_331, 1_000_001} {
		h := uint64(runtime.ChainHeight())
		prev := PreviewWithdrawShares(w.id, amt, h)
		noCoins()
		got := xWithdraw(cross(cur), userR(l2), w.id, amt, maxU64)
		wantU(t, "withdraw preview == Withdraw", prev, got)
	}
	for _, amt := range []uint64{10_000_019, 3_333_337, 1_000_003} {
		h := uint64(runtime.ChainHeight())
		prev := PreviewBorrowShares(w.id, amt, h)
		noCoins()
		got := xBorrow(cross(cur), userR(b2), w.id, amt, maxU64)
		wantU(t, "borrow preview == Borrow", prev, got)
	}
	wantLocalPanic(t, "supply preview of zero", func() { PreviewSupplyShares(w.id, 0, 1) }, "cribb:")
}

// ---- CreateMarketSimple ----

func xCreateMarketSimple(cur realm, c runtime.Realm, key string, dec uint64, ltv uint64, q uint64) uint64 {
	testing.SetRealm(c)
	cfg := tCfg()
	return CreateMarketSimple(cross(cur), key,
		ltv, cfg.LiquidationThresholdBps, cfg.LiquidationBonusBps,
		cfg.BaseRateBps, cfg.SlopeLowBps, cfg.SlopeHighBps, cfg.KinkBps,
		cfg.ReserveFactorBps, dec,
		cfg.MaxPriceAgeBlocks, cfg.MaxPriceJumpBps, cfg.MinDebtAssets, q)
}

func TestCreateMarketSimpleEqualsCreateMarket(cur realm, t *testing.T) {
	saved := eng
	defer func() { eng = saved; noCoins() }()
	eng = newEngine(initialAdmin)
	noCoins()

	id := xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK, 6, 7000, 2)
	ms, ok := eng.getMarket(id)
	wantTrue(t, "market created", ok)
	wantTrue(t, "config identical to tCfg()", ms.InitialConfig == tCfg() && ms.M.Config == tCfg())
	wantTrue(t, "token path", ms.TokenPath == keyCTK)
	wantU(t, "quorum", ms.MinQuorum, 2)

	// same guards as CreateMarket
	wantPanic(t, "duplicate", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK, 6, 7000, 2) }, string(ErrDuplicateMarket))
	wantPanic(t, "decimals mismatch vs token", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 6, 7000, 2) }, string(ErrTokenDecimals))
	wantPanic(t, "invalid LTV", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 8, 9000, 2) }, string(pcribb.ErrInvalidLtv))
	wantPanic(t, "zero quorum", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 8, 7000, 0) }, string(ErrInvalidQuorum))
	wantPanic(t, "malformed key", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), "nope", 8, 7000, 2) }, string(ErrTokenKeyInvalid))

	// uint8 wraparound must be impossible: 256+8 would narrow to 8 and match the 8-decimal token
	wantPanic(t, "decimals 264 must not wrap to 8", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 264, 7000, 2) }, string(pcribb.ErrInvalidDecimals))
	wantPanic(t, "decimals 19", func() { xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 19, 7000, 2) }, string(pcribb.ErrInvalidDecimals))
	wantTrue(t, "no market created by failed calls", eng.nextMarketID == 2)

	// payments are rejected like CreateMarket
	wantPanic(t, "attached coins", func() {
		testing.SetOriginSend(chainCoins(1))
		xCreateMarketSimple(cross(cur), userR(initialAdmin), keyCTK8, 8, 7000, 2)
	}, "does not accept coins")
}

func chainCoins(n int64) chain.Coins { return chain.Coins{{Denom: "ugnot", Amount: n}} }

// wantLocalPanic is for plain (non-crossing) functions: revive() only sees panics
// that cross a realm boundary, so a same-realm panic is caught with recover().
func wantLocalPanic(t *testing.T, label string, f func(), contains string) {
	t.Helper()
	msg := ""
	func() {
		defer func() {
			if r := recover(); r != nil {
				switch x := r.(type) {
				case string:
					msg = x
				case error:
					msg = x.Error()
				default:
					msg = "non-string panic"
				}
			}
		}()
		f()
	}()
	if msg == "" {
		t.Fatalf("%s: expected a panic containing %q, got none", label, contains)
	}
	if !strings.Contains(msg, contains) {
		t.Fatalf("%s: panic %q does not contain %q", label, msg, contains)
	}
}

// Interest accrues between transactions; a view asked for a later height must
// show the debt a Repay at that height would face, not the stale stored debt.
func TestPositionViewAccruesInterest(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	gOpenLoan(cross(cur), w)
	borrower := gAddr("borrower")
	h := uint64(runtime.ChainHeight())
	ms, _ := eng.getMarket(w.id)
	pos := eng.getPos(w.id, borrower)
	stored, _ := positionDebt(ms.M, pos.BorrowShares)

	later := h + 100_000
	acc, applied := marketAsOf(ms, later)
	wantTrue(t, "accrual applied in the copy", applied)
	want, _ := positionDebt(acc, pos.BorrowShares)
	wantTrue(t, "accrued debt exceeds stored debt", want > stored)
	pj := PositionJSON(w.id, borrower, later)
	wantHas(t, "view debt equals accrued debt", pj, `"debtAssets":"`+u64s(want)+`"`)
	wantHas(t, "accrued flag", pj, `"accrued":true`)
	// and the lender's claim is the accrued claim, exactly
	lj := PositionJSON(w.id, gAddr("lender"), later)
	lender := eng.getPos(w.id, gAddr("lender"))
	accClaim, _ := pcribb.AssetsForSupplyShares(acc, lender.SupplyShares)
	storedClaim, _ := pcribb.AssetsForSupplyShares(ms.M, lender.SupplyShares)
	wantTrue(t, "lender claim grows with accrued interest", accClaim > storedClaim)
	wantHas(t, "view lender claim equals accrued claim", lj, `"supplyAssets":"`+u64s(accClaim)+`"`)
}

// Prints the exact view output the frontend parses. Run with -v; the lines
// starting FIXTURE| are captured by tools/gen_view_fixtures.py into
// frontend/tests/fixtures/. Asserts only that each output is valid JSON.
func TestPrintViewFixtures(cur realm, t *testing.T) {
	w := newGWorld(cross(cur), t)
	defer w.restore()
	gOpenLoan(cross(cur), w)
	testing.SkipHeights(10)
	h := uint64(runtime.ChainHeight())
	out := map[string]string{
		"market":          MarketJSON(w.id, h),
		"market_noheight": MarketJSON(w.id, 0),
		"position":        PositionJSON(w.id, gAddr("borrower"), h),
		"position_empty":  PositionJSON(w.id, gAddr("nobody"), h),
		"oracle":          OracleJSON(w.id, h),
	}
	for _, k := range []string{"market", "market_noheight", "position", "position_empty", "oracle"} {
		wantTrue(t, k+" is valid JSON", validJSON(out[k]))
		println("FIXTURE|" + k + "|" + out[k])
	}
	println("FIXTURE|realm_address|" + RealmAddress())
	println("FIXTURE|preview_supply|" + u64s(PreviewSupplyShares(w.id, 1_000_003, h)))
	println("FIXTURE|market_count|" + u64s(MarketCount()))
	println("FIXTURE|height|" + u64s(h))
}
