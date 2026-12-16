package gimbal

import "testing"

func dec(s string) U256 {
	v, e := ParseU256(s)
	must(e)
	return v
}
func at(t int32) U256 {
	p, e := TickToSqrtPriceX96(t)
	must(e)
	return p
}

func TestTickVectors(t *testing.T) {
	if at(MinTick).String() != "4295128739" ||
		at(MaxTick).String() != "1461446703485210103287273052203988822378723970342" ||
		at(13825) != (U256{[4]uint64{2554428856032025540, 8573357082}}) ||
		at(13825).String() != "158150523946733743214110170052" ||
		at(13823).String() != "158134710475686174596650505001" {
		t.Fatal("tick boundary")
	}
	for i, s := range []string{"158150621495763638651228135428", "158134806568264225473093173789"} {
		tick := int32(13825-2*i)
		if dec(s).Lt(at(tick)) || !dec(s).Lt(at(tick+1)) { t.Fatal("slot0 interval", tick) }
	}
}

func TestFullPrecision(t *testing.T) {
	m := dec("115792089237316195423570985008687907853269984665640564039457584007913129639935")
	q, e := MulDiv(m, m, m)
	if e != nil || q != m { t.Fatal("wide quotient") }
	if _, e = MulDiv(m, m, m.MustSub(OneU256())); e == nil { t.Fatal("wide overflow") }
	if _, e = ParseU256(m.String()+"0"); e == nil { t.Fatal("parse overflow") }
	if _, _, e = DivMod(m, U256{}); e == nil { t.Fatal("zero divisor") }
	if Sqrt(m) != OneU256().Lsh(128).MustSub(OneU256()) { t.Fatal("floor sqrt") }
	q, e = MulDivRoundingUp(U256FromUint64(5), U256FromUint64(3), U256FromUint64(4))
	if e != nil || q != U256FromUint64(4) { t.Fatal("ceil quotient") }
	if _, e = ValueInToken0(1, maxI64, at(MaxTick)); e != nil { t.Fatal(e) }
}

func TestOracleAndPolicy(t *testing.T) {
	for i, d := range []int64{-1, -301} {
		tick, e := ComputeTwapTick([]int64{0, d}, 300)
		if e != nil || tick != -1-int32(i) { t.Fatal("TWAP floor", d) }
	}
	if CheckRebalanceSafety(1, 0, 1, 10, 19, 10) == nil ||
		CheckRebalanceSafety(1, 0, 1, 10, 20, 10) != nil { t.Fatal("cooldown boundary") }
	if AlignTickFloor(-1, 60) != -60 || AlignTickFloor(-60, 60) != -60 { t.Fatal("tick floor") }

	p := AsymmetricTrendPolicy{}
	l, h, ok := p.ComputeRange(60, 0, 60, 0, 0)
	if !ok || l != -300 || h != 900 { t.Fatal("positive trend", l, h) }
	l, h, ok = p.ComputeRange(-60, 0, 60, 0, 0)
	if !ok || l != -900 || h != 300 { t.Fatal("negative trend") }

	out, e := MinSwapOutFromTwap(1000000, true, 0, 3000, 15, 100)
	// 997000 gross, 1495 router fee, then 1% slippage.
	if e != nil || out != 985549 { t.Fatal("fee order", out) }
}

func post(x, y, n, out int64, dir bool) (int64, int64) {
	if dir { return x-n, y+out }
	return x+out, y-n
}

func TestOptimalSwap(t *testing.T) {
	a, b := bounds(-600, 240)
	cases := []struct { tick int32; x, y int64; dir bool }{
		{0, 2000000, 0, true}, {0, 0, 2000000, false}, {0, 1500000, 250000, true},
		{-660, 0, 2000000, false}, {300, 2000000, 0, true},
	}
	for _, c := range cases {
		p := at(c.tick)
		dir, n, out, e := OptimalRebalanceSwap(c.x, c.y, p, a, b, 3000, 15)
		if e != nil || dir != c.dir || n <= 0 || out <= 0 { t.Fatal("swap", c.tick, n, e) }
		x, y := post(c.x, c.y, n, out, dir)
		got, e := LiquidityForAmounts(p, a, b, x, y)
		if e != nil { t.Fatal(e) }
		u, w, e := amounts(p, a, b, got, true)
		if e != nil || u > x || w > y { t.Fatal("funding") }
		dust, e := ValueInToken0(x-u, y-w, p)
		if e != nil { t.Fatal(e) }
		value, e := ValueInToken0(x, y, p)
		if e != nil { t.Fatal(e) }
		limit, _, _ := DivMod(value, U256FromUint64(100))
		if !dust.Lt(limit) { t.Fatal("idle value >= 1%") }

		// Equal-value allocation at spot, including the starting inventory.
		v0, e := quoteRaw(c.x, true, p)
		if e != nil { t.Fatal(e) }
		in1, e := v0.ToInt64()
		if e != nil { t.Fatal(e) }
		halfDir := in1 > c.y
		half := (c.y-in1)/2
		if halfDir {
			q, _ := quoteRaw(c.y, false, p)
			base, _ := q.ToInt64()
			half = (c.x-base)/2
		}
		q, e := quote(half, halfDir, p, 3000, 15)
		if e != nil { t.Fatal(e) }
		halfOut, _ := q.ToInt64()
		nx, ny := post(c.x, c.y, half, halfOut, halfDir)
		naive, e := LiquidityForAmounts(p, a, b, nx, ny)
		if e != nil || !got.Gt(naive) { t.Fatal("50/50 comparison", c.tick) }
		if (p.Lte(a) || p.Gte(b)) && (n != 2000000 || !dust.Lt(U256FromUint64(2))) {
			t.Fatal("one-sided target")
		}
	}
	a, b = bounds(-600, 600)
	_, n, _, e := OptimalRebalanceSwap(1000000, 1000100, Q96(), a, b, 3000, 15)
	if e != nil || n != 0 { t.Fatal("balanced inventory") }
}

func TestLiquiditySweep(t *testing.T) {
	for tick := int32(-120000); tick <= 120000; tick += 5000 {
		p := at(tick)
		a, b := bounds(tick-600, tick+240)
		for _, pair := range [][2]int64{{0, 2000000}, {1, 1}, {90000000, 715003}, {450007, 85110000}} {
			l, e := LiquidityForAmounts(p, a, b, pair[0], pair[1])
			if e != nil { t.Fatal(e) }
			x, y, e := AmountsForLiquidity(p, a, b, l)
			if e != nil || x > pair[0] || y > pair[1] { t.Fatal("burn exceeds deposit", tick) }
			c0, c1, e := amounts(p, a, b, l, true)
			if e != nil || c0 > pair[0] || c1 > pair[1] || c0-x > 1 || c1-y > 1 {
				t.Fatal("mint rounding", tick)
			}
		}
	}
}

// Single-position DEX ledger. Vault balances change on settlement.
type testDex struct {
	spot, twap, lo, hi int32
	id uint64
	liq U256
	x, y, fees0, fees1 int64
	mints, moves, swaps int
	partialBps int64
	wallet map[string][2]int64
}

func newDex() *testDex { return &testDex{wallet: make(map[string][2]int64)} }
func (m *testDex) GetSlot0() (U256, int32, error) { return at(m.spot), m.spot, nil }
func (m *testDex) Observe(w uint32) ([]int64, error) {
	return []int64{0, int64(m.twap)*int64(w)}, nil
}
func (m *testDex) Balances() (int64, int64) { return m.x, m.y }

func (m *testDex) Pull(who string, x, y int64) error {
	v := m.wallet[who]
	if x < 0 || y < 0 || v[0] < x || v[1] < y { return errRange }
	m.wallet[who] = [2]int64{v[0]-x, v[1]-y}
	m.x, m.y = sum(m.x, x), sum(m.y, y)
	return nil
}
func (m *testDex) Pay(who string, x, y int64) error {
	if x < 0 || y < 0 || x > m.x || y > m.y { return errRange }
	v := m.wallet[who]
	m.wallet[who] = [2]int64{sum(v[0], x), sum(v[1], y)}
	m.x, m.y = m.x-x, m.y-y
	return nil
}
func (m *testDex) Swap(dir bool, n, min int64) (int64, int64, error) {
	inUsed := n
	if m.partialBps > 0 && m.partialBps < 10000 {
		inUsed = n * m.partialBps / 10000
		if inUsed < 1 { inUsed = 1 }
	}
	v, e := quote(inUsed, dir, at(m.spot), 3000, 15)
	if e != nil { return 0, 0, e }
	out, e := v.ToInt64()
	if e != nil || out < min || (dir && inUsed > m.x) || (!dir && inUsed > m.y) { return 0, 0, errRange }
	m.x, m.y = post(m.x, m.y, inUsed, out, dir)
	m.swaps++
	return inUsed, out, nil
}
func (m *testDex) fill(x, y int64) (Fill, error) {
	a, b := bounds(m.lo, m.hi)
	p := at(m.spot)
	l, e := LiquidityForAmounts(p, a, b, x, y)
	if e != nil || l.IsZero() { return Fill{}, errRange }
	u, w, e := amounts(p, a, b, l, true)
	if e != nil || u > x || w > y || u > m.x || w > m.y { return Fill{}, errRange }
	m.x, m.y = m.x-u, m.y-w
	m.liq = m.liq.MustAdd(l)
	return Fill{m.id, l, u, w}, nil
}
func (m *testDex) Mint(l, h int32, x, y int64) (Fill, error) {
	if m.id != 0 { return Fill{}, errRange }
	m.id, m.lo, m.hi = 26, l, h
	m.mints++
	return m.fill(x, y)
}
func (m *testDex) IncreaseLiquidity(id uint64, x, y int64) (Fill, error) {
	if id != m.id { return Fill{}, errRange }
	return m.fill(x, y)
}
func (m *testDex) CollectFee(id uint64) (int64, int64, error) {
	if id != m.id { return 0, 0, errRange }
	x, y := m.fees0, m.fees1
	m.fees0, m.fees1 = 0, 0
	m.x, m.y = sum(m.x, x), sum(m.y, y)
	return x, y, nil
}
func (m *testDex) DecreaseLiquidity(id uint64, l U256) (Removal, error) {
	if id != m.id || l.Gt(m.liq) { return Removal{}, errRange }
	a, b := bounds(m.lo, m.hi)
	x, y, e := AmountsForLiquidity(at(m.spot), a, b, l)
	if e != nil { return Removal{}, e }
	m.liq = m.liq.MustSub(l)
	m.x, m.y = sum(m.x, x), sum(m.y, y)
	f, g, e := m.CollectFee(id)
	return Removal{x, y, f, g}, e
}
func (m *testDex) Reposition(id uint64, l, h int32, x, y int64) (Fill, error) {
	if !m.liq.IsZero() || id != m.id { return Fill{}, errRange }
	m.moves++
	m.lo, m.hi = l, h
	return m.fill(x, y)
}

func vault(l, h int32) *VaultState {
	c := VaultConfig{
		Manager: "admin", Treasury: "treasury", TickSpacing: 60, MaxDeviation: 30,
		Window: 300, PoolFeePips: 3000, RouterFeeBps: 15, MaxSlippageBps: 100, Cooldown: 60,
	}
	v, e := NewVault(c, TightFeePolicy{}, l, h)
	must(e)
	return v
}

func TestDonationAndLockedShares(t *testing.T) {
	m, v := newDex(), vault(0, 60)
	m.wallet["first"] = [2]int64{1002, 0}
	n, e := v.Deposit(m, "first", 1002, 0, 1) // Initial redeemable NAV is 1001.
	if e != nil || n != 1 || v.TotalSupply != 1001 { t.Fatal("initial lock") }

	m.x += 1000000000
	before := v.nav(m, Q96(), 0, 0)
	m.wallet["second"] = [2]int64{1000000, 0}
	n, e = v.Deposit(m, "second", 1000000, 0, 1)
	if e != nil || n != 1 { t.Fatal("share price after donation", n) }
	actual := v.nav(m, Q96(), 0, 0).MustSub(before)
	q, rem, e := divWide(Mul512(actual, U256FromUint64(1001)), before)
	if e != nil || q != U256FromInt64(n) || !rem.Lt(before) { t.Fatal("issuance ratio") }

	x, _, e := v.Withdraw(m, "first", 1, 0, 0)
	if e != nil || x >= 1000000 || v.TotalSupply != DeadShares+1 {
		t.Fatal("first holder payout", x)
	}
	x, _, e = v.Withdraw(m, "second", 1, 0, 0)
	if e != nil || x < 998000 || v.TotalSupply != DeadShares {
		t.Fatal("second holder payout", x)
	}
	if _, _, e = v.Withdraw(m, "first", 1, 0, 0); e == nil { t.Fatal("redeemed locked shares") }
}

func TestVaultLifecycle(t *testing.T) {
	m, v := newDex(), vault(-300, 300)
	m.wallet["alice"] = [2]int64{2000000, 2000000}
	m.wallet["bob"] = [2]int64{2000000, 0}

	a, e := v.Deposit(m, "alice", 2000000, 2000000, 1)
	if e != nil || a <= 0 || m.swaps != 0 { t.Fatal("dual deposit") }
	id := v.PositionID
	b, e := v.Deposit(m, "bob", 2000000, 0, 1)
	if e != nil || b <= 0 || m.swaps != 1 || m.mints != 1 { t.Fatal("zap deposit") }

	old := v.Liquidity
	before := v.nav(m, Q96(), 0, 0)
	m.fees0, m.fees1 = 10000, 10000
	if e = v.Compound(m, "keeper"); e != nil { t.Fatal(e) }
	gain := v.nav(m, Q96(), 0, 0).MustSub(before)
	if m.wallet["treasury"] != ([2]int64{700, 700}) || m.wallet["keeper"] != ([2]int64{300, 300}) ||
		!v.Liquidity.Gt(old) || gain.Lt(U256FromUint64(17998)) || gain.Gt(U256FromUint64(18002)) {
		t.Fatal("fee distribution or reinvestment")
	}

	if v.SetPolicy("bob", NarrowBandPolicy{}) == nil { t.Fatal("unauthorized switch") }
	must(v.SetPolicy("admin", NarrowBandPolicy{}))
	m.spot, m.twap = 160, 140 // spot past the trigger, its 5-minute average not
	if v.Rebalance(m, "keeper", 300) == nil || m.moves != 0 { t.Fatal("spot-only trigger") }
	v.Config.MaxDeviation = 120 // spot 90 ticks over the average: the new range would trigger again at once
	m.spot, m.twap = 420, 330
	if v.Rebalance(m, "keeper", 300) == nil || m.moves != 0 { t.Fatal("re-triggering range") }
	v.Config.MaxDeviation = 30
	m.spot, m.twap = 420, 0
	old = v.Liquidity
	if v.Rebalance(m, "keeper", 300) == nil || m.moves != 0 || v.Liquidity != old {
		t.Fatal("spot manipulation")
	}
	m.twap = 420
	if e = v.Rebalance(m, "keeper", 300); e != nil { t.Fatal(e) }
	if v.PositionID != id || m.moves != 1 || m.mints != 1 || v.Lower != 300 || v.Upper != 540 ||
		len(v.History) != 1 || v.History[0].ID != id || m.liq != v.Liquidity {
		t.Fatal("in-place reposition")
	}

	la, lb := bounds(v.Lower, v.Upper)
	u, w, e := AmountsForLiquidity(at(420), la, lb, v.Liquidity)
	if e != nil { t.Fatal(e) }
	fair0, fair1, e := CalcWithdrawAmounts(b, v.TotalSupply, sum(m.x, u), sum(m.y, w))
	if e != nil { t.Fatal(e) }
	x, y, e := v.Withdraw(m, "bob", b, 0, 0)
	if e != nil || x > fair0+1 || y > fair1+1 || x < fair0-2 || y < fair1-2 ||
		m.wallet["bob"] != ([2]int64{x, y}) || v.SharesOf("bob") != 0 || v.TotalSupply != a+DeadShares ||
		v.Liquidity != m.liq || m.x < 0 || m.y < 0 {
		t.Fatal("pro-rata settlement", x, y, fair0, fair1)
	}

	// Verify composable share transfer between accounts.
	half := a / 2
	if e = v.TransferShares("alice", "dao", half); e != nil { t.Fatal(e) }
	if v.SharesOf("alice") != a-half || v.SharesOf("dao") != half { t.Fatal("transfer shares") }
}

func TestSyncSharesAndPartialSwap(t *testing.T) {
	m, v := newDex(), vault(-300, 300)
	m.wallet["alice"] = [2]int64{2000000, 0}
	m.partialBps = 9950
	n, e := v.Deposit(m, "alice", 2000000, 0, 1)
	if e != nil || n <= 0 || m.swaps != 1 || m.x <= 0 { t.Fatal("partial swap deposit", n, m.x, e) }

	v.SyncShares("alice", n-500)
	v.SyncShares("carol", 500)
	x, y, e := v.Withdraw(m, "carol", 500, 0, 0)
	if e != nil || (x == 0 && y == 0) || v.SharesOf("carol") != 0 {
		t.Fatal("synced external transfer withdraw", x, y, e)
	}
}
