package cribb

import (
	"testing"

	pcribb "gno.land/p/g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm/cribb"
)

// MILESTONE 02 TESTS - NOT YET EXECUTED BY THE AUTHOR (no Gno toolchain was
// available). They exercise the realm's accounting ENGINE (engine.gno,
// oracle.gno, storage.gno) with in-memory fakes for the native bank and the
// collateral token. They do NOT exercise actions.gno (crossing wrappers,
// chain/banker, chain/runtime) and they do NOT prove compatibility with any
// real GRC20 token or registry. See BUILD_STATUS.md.
//
// Sections:
//   A. Pure package tests ........ live in p/.../cribb/math_test.gno (Milestone 01)
//   B. Realm integration tests ... this file (engine + fakes)
//   C. External Onyx integration . NOT WRITTEN: require a verified GRC20 adapter,
//                                  a live registry and a deployed realm.

const (
	pathA   = "gno.land/r/test/tokena"
	pathB   = "gno.land/r/test/tokenb"
	pathNil = "gno.land/r/test/niltoken"
	p0      = uint64(2_000_000_000_000) // 2 GNOT per token (M01 price convention)
	maxU64  = uint64(18_446_744_073_709_551_615)
)

var (
	tAdmin   = address("g1admin")
	tCreator = address("g1creator")
	tR1      = address("g1reporter1")
	tR2      = address("g1reporter2")
	tR3      = address("g1reporter3")
	tLender  = address("g1lender")
	tBorrow  = address("g1borrower")
	tBorrow2 = address("g1borrower2")
	tLiq     = address("g1liquidator")
	tSelf    = address("g1realm")
)

func tCfg() pcribb.RiskConfig {
	return pcribb.RiskConfig{
		LtvBps:                  7000,
		LiquidationThresholdBps: 8000,
		LiquidationBonusBps:     500,
		BaseRateBps:             200,
		SlopeLowBps:             800,
		SlopeHighBps:            30000,
		KinkBps:                 8000,
		ReserveFactorBps:        1000,
		CollateralDecimals:      6,
		MaxPriceAgeBlocks:       1000,
		MaxPriceJumpBps:         2000,
		MinDebtAssets:           1000,
	}
}

// ---------------------------------------------------------------------------
// Fakes
// ---------------------------------------------------------------------------

type fakeBank struct {
	balance  uint64
	paid     map[address]uint64
	failSend bool
}

func (b *fakeBank) Balance() uint64 { return b.balance }

func (b *fakeBank) Send(to address, amt uint64) error {
	if b.failSend || amt > b.balance {
		return ErrNativeSendFailed
	}
	b.balance -= amt
	b.paid[to] += amt
	return nil
}

type fakeToken struct {
	self             address
	decimals         uint8
	bal              map[address]uint64
	allow            map[address]uint64
	failTransferFrom bool
	failTransfer     bool
	feeBps           uint64 // fee-on-transfer simulation (taken from the receiver)
	extraDebit       uint64 // outgoing-transfer misbehaviour: extra amount burned from the sender
	world            *world
	reentryMode      uint8 // 0=off, 1=probe during TransferFrom, 2=probe during Transfer
}

func newFakeToken(decimals uint8) *fakeToken {
	return &fakeToken{self: tSelf, decimals: decimals, bal: map[address]uint64{}, allow: map[address]uint64{}}
}

func (t *fakeToken) Decimals() uint8            { return t.decimals }
func (t *fakeToken) BalanceOf(a address) uint64 { return t.bal[a] }
func (t *fakeToken) runProbe() {
	if t.reentryMode != 0 {
		t.reentryMode = 0
		t.world.runReentryProbe()
	}
}

func (t *fakeToken) TransferFrom(from, to address, amount uint64) error {
	if t.reentryMode == 1 { t.runProbe() }
	if t.failTransferFrom || t.allow[from] < amount || t.bal[from] < amount {
		return ErrTokenTransferFailed
	}
	t.allow[from] -= amount
	t.bal[from] -= amount
	t.bal[to] += amount - amount*t.feeBps/10000
	return nil
}

func (t *fakeToken) Transfer(to address, amount uint64) error {
	if t.reentryMode == 2 { t.runProbe() }
	if t.failTransfer || t.bal[t.self] < amount+t.extraDebit {
		return ErrTokenTransferFailed
	}
	t.bal[t.self] -= amount + t.extraDebit
	t.bal[to] += amount
	return nil
}

type world struct {
	e               *Engine
	bank            *fakeBank
	toks            map[string]*fakeToken
	height          uint64
	reentryMarketID uint64
	reentryErrors   []error
}

func newWorld() *world {
	w := &world{
		e:      newEngine(tAdmin),
		bank:   &fakeBank{paid: map[address]uint64{}},
		toks:   map[string]*fakeToken{},
		height: 100,
	}
	w.toks[pathA] = newFakeToken(6)
	w.toks[pathB] = newFakeToken(6)
	w.toks[pathA].world = w
	w.toks[pathB].world = w
	return w
}

func (w *world) Resolve(path string) (CollateralToken, error) {
	if path == pathNil {
		return nil, nil
	}
	t, ok := w.toks[path]
	if !ok {
		return nil, ErrTokenNotRegistered
	}
	return t, nil
}

// runReentryProbe is an explicit test mode instead of a function-valued hook.
// It attempts every state-changing entry in turn while the outer token call
// holds the engine lock; each attempt must fail with ErrReentrant.
func (w *world) runReentryProbe() {
	id := w.reentryMarketID
	_, e1 := w.e.supply(w.env(tLender), id, 100, 0)
	_, e2 := w.e.withdraw(w.env(tLender), id, 1, maxU64)
	_, e3 := w.e.borrow(w.env(tBorrow), id, 1, maxU64)
	e4 := w.e.depositCollateral(w.env(tBorrow), id, 1)
	e5 := w.e.withdrawCollateral(w.env(tBorrow), id, 1)
	_, e6 := w.e.repay(w.env(tBorrow), id, 1)
	_, _, e7 := w.e.liquidate(w.env(tLiq), id, tBorrow, 1, 0)
	_, e8 := w.e.createMarket(w.env(tCreator), "gno.land/r/test/reenter", tCfg(), 1)
	w.reentryErrors = append(w.reentryErrors, e1, e2, e3, e4, e5, e6, e7, e8)
}

func (w *world) env(c address) Env {
	return Env{Caller: c, Self: tSelf, Height: w.height, Bank: w.bank, Tokens: w}
}

// Helpers simulating attached coins: the realm balance rises BEFORE the call,
// and, on failure, is reduced again (the VM reverts the transaction).
func (w *world) supply(c address, id, amt, minShares uint64) (uint64, error) {
	w.bank.balance += amt
	s, err := w.e.supply(w.env(c), id, amt, minShares)
	if err != nil {
		w.bank.balance -= amt
	}
	return s, err
}

func (w *world) repay(c address, id, amt uint64) (uint64, error) {
	w.bank.balance += amt
	a, err := w.e.repay(w.env(c), id, amt)
	if err != nil {
		w.bank.balance -= amt
	}
	return a, err
}

func (w *world) liquidate(c address, id uint64, b address, amt, minOut uint64) (uint64, uint64, error) {
	w.bank.balance += amt
	r, s, err := w.e.liquidate(w.env(c), id, b, amt, minOut)
	if err != nil {
		w.bank.balance -= amt
	}
	return r, s, err
}

func (w *world) fundToken(path string, user address, amt uint64) {
	t := w.toks[path]
	t.bal[user] += amt
	t.allow[user] += amt
}

func (w *world) addReporters() {
	for _, r := range []address{tR1, tR2, tR3} {
		if err := w.e.addReporter(w.env(tAdmin), r); err != nil {
			panic(err.Error())
		}
	}
}

func (w *world) newMarket(path string, cfg pcribb.RiskConfig, quorum uint64) uint64 {
	id, err := w.e.createMarket(w.env(tCreator), path, cfg, quorum)
	if err != nil {
		panic(err.Error())
	}
	return id
}

// price makes all three reporters submit the same price at the current height.
func (w *world) price(id, p uint64) {
	for _, r := range []address{tR1, tR2, tR3} {
		if _, err := w.e.submitPrice(w.env(r), id, p); err != nil {
			panic(err.Error())
		}
	}
}

// openMarket: reporters, market with quorum 2, accepted price p0.
func (w *world) openMarket(path string, cfg pcribb.RiskConfig) uint64 {
	if w.e.reporterCount() == 0 {
		w.addReporters()
	}
	id := w.newMarket(path, cfg, 2)
	w.price(id, p0)
	return id
}

func (w *world) deposit(path string, id uint64, user address, amt uint64) {
	w.fundToken(path, user, amt)
	if err := w.e.depositCollateral(w.env(user), id, amt); err != nil {
		panic(err.Error())
	}
}

// fullSetup: market 1 (token A) with price p0, lender supplied 1e9 ugnot,
// borrower deposited 1e8 collateral units (100 tokens = 200 GNOT).
func fullSetup() (*world, uint64) {
	w := newWorld()
	id := w.openMarket(pathA, tCfg())
	if _, err := w.supply(tLender, id, 1_000_000_000, 0); err != nil {
		panic(err.Error())
	}
	w.deposit(pathA, id, tBorrow, 100_000_000)
	return w, id
}

func (w *world) borrowMax(id uint64) {
	if _, err := w.e.borrow(w.env(tBorrow), id, 140_000_000, maxU64); err != nil {
		panic(err.Error())
	}
}

func (w *world) injectReserves(id, x uint64) {
	ms, _ := w.e.getMarket(id)
	ms.M.TotalReserves += x
	ms.Cash += x
	w.e.totalCash += x
	w.bank.balance += x
	w.e.setMarket(ms)
}

type stateView struct {
	ms        MarketState
	p1, p2, p3 pcribb.Position
	totalCash uint64
}

func (w *world) view(id uint64, a, b, c address) stateView {
	ms, _ := w.e.getMarket(id)
	return stateView{ms: ms, p1: w.e.getPos(id, a), p2: w.e.getPos(id, b), p3: w.e.getPos(id, c), totalCash: w.e.totalCash}
}

func wantU(t *testing.T, label string, got, want uint64) {
	if got != want {
		t.Fatalf("%s: got %d want %d", label, got, want)
	}
}

func wantOK(t *testing.T, label string, err error) {
	if err != nil {
		t.Fatalf("%s: unexpected error: %s", label, err.Error())
	}
}

func wantErr(t *testing.T, label string, err error, want error) {
	if err == nil {
		t.Fatalf("%s: expected error %s, got nil", label, want.Error())
	}
	if err.Error() != want.Error() {
		t.Fatalf("%s: expected error %s, got %s", label, want.Error(), err.Error())
	}
}

func wantTrue(t *testing.T, label string, ok bool) {
	if !ok {
		t.Fatalf("%s: condition false", label)
	}
}

// checkAll verifies the invariants that must hold at every quiescent point.
func checkAll(t *testing.T, w *world) {
	var sumCash uint64
	for marketID := uint64(1); marketID < w.e.nextMarketID; marketID++ {
		ms, ok := w.e.getMarket(marketID)
		if !ok { continue }
		if err := checkMarket(ms); err != nil {
			t.Fatalf("market %d: %s", ms.ID, err.Error())
		}
		var sShares, bShares, coll uint64
		prefix := padID(ms.ID) + "/"
		for i := 0; i < w.e.positions.Size(); i++ {
			key, pv := w.e.positions.GetByIndex(i)
			if len(key) < len(prefix) || key[:len(prefix)] != prefix { continue }
			p := pv.(pcribb.Position)
			sShares += p.SupplyShares
			bShares += p.BorrowShares
			coll += p.CollateralAmount
		}
		if sShares != ms.M.TotalSupplyShares {
			t.Fatalf("market %d: supply shares %d != sum of positions %d", ms.ID, ms.M.TotalSupplyShares, sShares)
		}
		if bShares != ms.M.TotalBorrowShares {
			t.Fatalf("market %d: borrow shares %d != sum of positions %d", ms.ID, ms.M.TotalBorrowShares, bShares)
		}
		if coll != ms.TotalCollateral {
			t.Fatalf("market %d: collateral %d != sum of positions %d", ms.ID, ms.TotalCollateral, coll)
		}
		if pcribb.AvailableLiquidity(ms.M) > ms.Cash {
			t.Fatalf("market %d: lendable liquidity exceeds cash", ms.ID)
		}
		sumCash += ms.Cash
	}
	if sumCash != w.e.totalCash {
		t.Fatalf("sum of market cash %d != totalCash %d", sumCash, w.e.totalCash)
	}
	if w.bank.balance < w.e.totalCash {
		t.Fatalf("realm balance %d does not back accounted cash %d", w.bank.balance, w.e.totalCash)
	}
	if w.e.locked {
		t.Fatalf("reentrancy lock left set")
	}
}

// ===========================================================================
// B1. Market creation and administration
// ===========================================================================

func TestCreateMarket(t *testing.T) {
	w := newWorld()
	w.addReporters()
	cfg := tCfg()

	id, err := w.e.createMarket(w.env(tCreator), pathA, cfg, 2)
	wantOK(t, "create", err)
	wantU(t, "first id", id, 1)
	ms, ok := w.e.getMarket(1)
	wantTrue(t, "market stored", ok)
	wantTrue(t, "token path", ms.TokenPath == pathA)
	wantTrue(t, "creator", ms.Creator == tCreator)
	wantU(t, "creation height", ms.CreatedHeight, 100)
	wantU(t, "accrual height", ms.M.LastAccrualHeight, 100)
	wantTrue(t, "config frozen", ms.InitialConfig == cfg && ms.M.Config == cfg)
	wantTrue(t, "no price", !ms.HasPrice)
	wantU(t, "quorum", ms.MinQuorum, 2)
	wantU(t, "cash", ms.Cash, 0)

	// Duplicate token, even from another creator.
	_, err = w.e.createMarket(w.env(tLender), pathA, cfg, 2)
	wantErr(t, "duplicate", err, ErrDuplicateMarket)
	wantU(t, "id not consumed", w.e.nextMarketID, 2)

	// A second token gets its own market with an independent id.
	id2, err := w.e.createMarket(w.env(tCreator), pathB, cfg, 3)
	wantOK(t, "second market", err)
	wantU(t, "second id", id2, 2)

	// Invalid risk configuration (checked by Milestone 01).
	bad := cfg
	bad.LtvBps = 0
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/x1", bad, 2)
	wantErr(t, "invalid ltv", err, pcribb.ErrInvalidLtv)
	bad = cfg
	bad.LiquidationThresholdBps = 9600
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/x2", bad, 2)
	wantErr(t, "unsafe threshold", err, pcribb.ErrLiquidationUnsafe)

	// Decimals mismatch, unregistered token, nil token, bad quorum.
	bad = cfg
	bad.CollateralDecimals = 8
	w.toks["gno.land/r/test/x3"] = newFakeToken(6)
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/x3", bad, 2)
	wantErr(t, "decimals", err, ErrTokenDecimals)
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/unknown", cfg, 2)
	wantErr(t, "unregistered", err, ErrTokenNotRegistered)
	_, err = w.e.createMarket(w.env(tCreator), pathNil, cfg, 2)
	wantErr(t, "nil token", err, ErrTokenNotRegistered)
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/x3", cfg, 0)
	wantErr(t, "quorum 0", err, ErrInvalidQuorum)
	_, err = w.e.createMarket(w.env(tCreator), "gno.land/r/test/x3", cfg, MaxReporters+1)
	wantErr(t, "quorum too big", err, ErrInvalidQuorum)
	wantTrue(t, "lock released", !w.e.locked)

	// A new market is not borrowable until it has a quorum price.
	_, err = w.e.borrow(w.env(tBorrow), 1, 1000, maxU64)
	wantErr(t, "unpriced market", err, ErrOracleUnavailable)
}

func TestUnverifiedRegistryFailsClosed(t *testing.T) {
	w := newWorld()
	env := w.env(tCreator)
	env.Tokens = unverifiedTokenResolver{}
	_, err := w.e.createMarket(env, pathA, tCfg(), 1)
	wantErr(t, "default resolver", err, ErrTokenRegistryUnverified)
}

func TestAdminControls(t *testing.T) {
	w := newWorld()
	id := w.openMarket(pathA, tCfg())
	auditBefore := w.e.audit.Size()

	wantErr(t, "add reporter by non-admin", w.e.addReporter(w.env(tCreator), address("g1x")), ErrNotAdmin)
	wantErr(t, "remove reporter by non-admin", w.e.removeReporter(w.env(tCreator), tR1), ErrNotAdmin)
	wantErr(t, "pause by non-admin", w.e.setPaused(w.env(tCreator), id, true), ErrNotAdmin)
	wantErr(t, "recover by non-admin", w.e.recoverOracle(w.env(tCreator), id), ErrNotAdmin)
	wantErr(t, "propose by non-admin", w.e.proposeAdmin(w.env(tCreator), tCreator), ErrNotAdmin)
	wantErr(t, "accept without proposal", w.e.acceptAdmin(w.env(tCreator)), ErrNotPendingAdmin)
	wantErr(t, "duplicate reporter", w.e.addReporter(w.env(tAdmin), tR1), ErrReporterExists)
	wantErr(t, "unknown reporter", w.e.removeReporter(w.env(tAdmin), address("g1nobody")), ErrNotReporter)
	wantErr(t, "pause unknown market", w.e.setPaused(w.env(tAdmin), 99, true), ErrUnknownMarket)
	wantU(t, "failed calls write no audit records", uint64(w.e.audit.Size()), uint64(auditBefore))

	wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))
	ms, _ := w.e.getMarket(id)
	wantTrue(t, "paused", ms.Paused)
	wantOK(t, "unpause", w.e.setPaused(w.env(tAdmin), id, false))
	ms, _ = w.e.getMarket(id)
	wantTrue(t, "unpaused", !ms.Paused)
	wantU(t, "audit records for pause+unpause", uint64(w.e.audit.Size()), uint64(auditBefore)+2)

	// Reporter limit.
	for i := w.e.reporterCount(); i < MaxReporters; i++ {
		wantOK(t, "fill registry", w.e.addReporter(w.env(tAdmin), address("g1rep"+u64s(i))))
	}
	wantErr(t, "registry full", w.e.addReporter(w.env(tAdmin), address("g1one-too-many")), ErrReporterLimit)

	// Two-step admin transfer; the old admin loses power only after acceptance.
	newAdmin := address("g1newadmin")
	wantOK(t, "propose", w.e.proposeAdmin(w.env(tAdmin), newAdmin))
	wantOK(t, "old admin still admin before accept", w.e.setPaused(w.env(tAdmin), id, false))
	wantErr(t, "wrong acceptor", w.e.acceptAdmin(w.env(tCreator)), ErrNotPendingAdmin)
	wantOK(t, "accept", w.e.acceptAdmin(w.env(newAdmin)))
	wantErr(t, "old admin locked out", w.e.setPaused(w.env(tAdmin), id, true), ErrNotAdmin)
	wantOK(t, "new admin works", w.e.setPaused(w.env(newAdmin), id, true))
}

// ===========================================================================
// B2. Oracle
// ===========================================================================

func TestMedianRule(t *testing.T) {
	wantU(t, "single", medianOf([]uint64{5}), 5)
	wantU(t, "odd unsorted", medianOf([]uint64{4, 1, 3}), 3)
	wantU(t, "even floors", medianOf([]uint64{1, 2}), 1)
	wantU(t, "even exact", medianOf([]uint64{1, 3}), 2)
	wantU(t, "even four values", medianOf([]uint64{10, 40, 20, 30}), 25)
	wantU(t, "no overflow at max", medianOf([]uint64{maxU64, maxU64}), maxU64)
	wantU(t, "even max-1,max", medianOf([]uint64{maxU64 - 1, maxU64}), maxU64-1)
	in := []uint64{3, 1, 2}
	_ = medianOf(in)
	wantTrue(t, "input not mutated", in[0] == 3 && in[1] == 1 && in[2] == 2)
}

func TestOracleQuorumDuplicatesAndMedian(t *testing.T) {
	w := newWorld()
	w.addReporters()
	id := w.newMarket(pathA, tCfg(), 2)

	_, err := w.e.submitPrice(w.env(tCreator), id, p0)
	wantErr(t, "unauthorized reporter", err, ErrNotReporter)
	_, err = w.e.submitPrice(w.env(tR1), id, 0)
	wantErr(t, "zero price", err, pcribb.ErrZeroPrice)
	_, err = w.e.submitPrice(w.env(tR1), 77, p0)
	wantErr(t, "unknown market", err, ErrUnknownMarket)

	// One reporter submitting repeatedly counts once and only overwrites itself.
	acc, err := w.e.submitPrice(w.env(tR1), id, p0+100)
	wantOK(t, "r1 first", err)
	wantTrue(t, "no quorum yet", !acc)
	acc, err = w.e.submitPrice(w.env(tR1), id, p0)
	wantOK(t, "r1 second", err)
	wantTrue(t, "still no quorum", !acc)
	fresh := w.e.freshPrices(id, w.height, 1000)
	wantU(t, "one fresh observation", uint64(len(fresh)), 1)
	wantU(t, "latest overwrote earlier", fresh[0], p0)
	_, err = w.e.borrow(w.env(tBorrow), id, 1000, maxU64)
	wantErr(t, "no quorum, no borrowing", err, ErrOracleUnavailable)

	// Second reporter: even median = floor((a+b)/2).
	acc, err = w.e.submitPrice(w.env(tR2), id, p0+3)
	wantOK(t, "r2", err)
	wantTrue(t, "quorum reached", acc)
	ms, _ := w.e.getMarket(id)
	wantTrue(t, "has price", ms.HasPrice)
	wantU(t, "even median floors", ms.Price.Price, p0+1)
	wantU(t, "aggregate height is chain height", ms.Price.Height, 100)

	// Third reporter: odd median is the middle value.
	acc, err = w.e.submitPrice(w.env(tR3), id, p0+10)
	wantOK(t, "r3", err)
	wantTrue(t, "accepted", acc)
	ms, _ = w.e.getMarket(id)
	wantU(t, "odd median", ms.Price.Price, p0+3)
}

func TestOracleStalenessFutureAndRotation(t *testing.T) {
	w := newWorld()
	w.addReporters()
	id := w.newMarket(pathA, tCfg(), 2)
	w.price(id, p0)
	ms, _ := w.e.getMarket(id)
	_, err := w.e.oraclePrice(ms, w.height)
	wantOK(t, "fresh", err)

	// Age exactly MaxPriceAgeBlocks is usable, one more is stale.
	_, err = w.e.oraclePrice(ms, w.height+1000)
	wantOK(t, "age == max", err)
	_, err = w.e.oraclePrice(ms, w.height+1001)
	wantErr(t, "age > max", err, ErrOracleStale)

	// Stale observations do not count toward quorum: new height, only R1 refreshes.
	w.height = 1101
	acc, err := w.e.submitPrice(w.env(tR1), id, p0)
	wantOK(t, "r1 refresh", err)
	wantTrue(t, "stale r2/r3 do not form quorum", !acc)
	ms, _ = w.e.getMarket(id)
	_, err = w.e.oraclePrice(ms, w.height)
	wantErr(t, "old price stale, quorum missing", err, ErrOracleStale)
	acc, err = w.e.submitPrice(w.env(tR2), id, p0)
	wantOK(t, "r2 refresh", err)
	wantTrue(t, "quorum restored", acc)
	ms, _ = w.e.getMarket(id)
	_, err = w.e.oraclePrice(ms, w.height)
	wantOK(t, "usable again", err)

	// A future-dated observation is never counted (heights come from the chain,
	// so this can only be injected directly; the aggregation must still skip it).
	w.e.observations.Set(posKey(id, tR3), pcribb.PriceObservation{Price: p0, Height: w.height + 5})
	wantU(t, "future observation ignored", uint64(len(w.e.freshPrices(id, w.height, 1000))), 2)
	// A zero-price observation is never counted either.
	w.e.observations.Set(posKey(id, tR3), pcribb.PriceObservation{Price: 0, Height: w.height})
	wantU(t, "zero observation ignored", uint64(len(w.e.freshPrices(id, w.height, 1000))), 2)

	// Rotation: removing R2 breaks quorum (only R1 fresh); adding R4 restores it.
	wantOK(t, "remove r2", w.e.removeReporter(w.env(tAdmin), tR2))
	ms, _ = w.e.getMarket(id)
	_, err = w.e.oraclePrice(ms, w.height)
	wantErr(t, "removed reporter no longer counts", err, ErrOracleQuorum)
	_, err = w.e.submitPrice(w.env(tR2), id, p0)
	wantErr(t, "removed reporter cannot submit", err, ErrNotReporter)
	r4 := address("g1reporter4")
	wantOK(t, "add r4", w.e.addReporter(w.env(tAdmin), r4))
	_, err = w.e.submitPrice(w.env(r4), id, p0)
	wantOK(t, "r4 submits", err)
	ms, _ = w.e.getMarket(id)
	_, err = w.e.oraclePrice(ms, w.height)
	wantOK(t, "rotation complete", err)
}

func TestOracleCircuitBreakerAndRecovery(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)

	// +20% exactly is inside the band and is accepted without tripping.
	w.price(id, 2_400_000_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "in-band move accepted", ms.Price.Price, 2_400_000_000_000)
	wantTrue(t, "not tripped", !ms.OracleTripped)

	// +50%: observations are stored, quorum median is rejected, breaker trips,
	// the old price is retained but unusable.
	big := uint64(3_600_000_000_000)
	_, err := w.e.submitPrice(w.env(tR1), id, big)
	wantOK(t, "r1", err)
	acc, err := w.e.submitPrice(w.env(tR2), id, big)
	wantOK(t, "r2 (no error on rejected jump)", err)
	wantTrue(t, "jump not accepted", !acc)
	ms, _ = w.e.getMarket(id)
	wantTrue(t, "tripped", ms.OracleTripped)
	wantU(t, "old price kept", ms.Price.Price, 2_400_000_000_000)

	// Everything that needs a price is blocked.
	_, err = w.e.borrow(w.env(tBorrow2), id, 1000, maxU64)
	wantErr(t, "borrow blocked", err, ErrOracleUnavailable)
	wantErr(t, "withdraw collateral blocked", w.e.withdrawCollateral(w.env(tBorrow), id, 1), ErrOracleUnavailable)
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1000, 0)
	wantErr(t, "liquidation blocked", err, ErrOracleUnavailable)
	// Repay and lender withdrawals stay available.
	_, err = w.repay(tBorrow, id, 10_000_000)
	wantOK(t, "repay allowed while tripped", err)

	// Recovery is admin-only, uses the reporters' median (admin supplies no
	// price), and is only valid while tripped.
	wantErr(t, "recover by non-admin", w.e.recoverOracle(w.env(tCreator), id), ErrNotAdmin)
	wantOK(t, "recover", w.e.recoverOracle(w.env(tAdmin), id))
	ms, _ = w.e.getMarket(id)
	wantU(t, "baseline is the quorum median", ms.Price.Price, big)
	wantTrue(t, "tripped cleared", !ms.OracleTripped)
	wantErr(t, "recover when healthy", w.e.recoverOracle(w.env(tAdmin), id), ErrNotTripped)

	// Jump protection is still active after recovery: another +50% trips again.
	w.price(id, 5_400_000_000_000)
	ms, _ = w.e.getMarket(id)
	wantTrue(t, "tripped again", ms.OracleTripped)

	// Recovery needs a fresh quorum.
	w.height += 2000
	wantErr(t, "no fresh quorum", w.e.recoverOracle(w.env(tAdmin), id), ErrOracleQuorum)
	checkAll(t, w)
}

// ===========================================================================
// B3. Lending: supply, withdraw, interest, repay
// ===========================================================================

func TestSupplyAndWithdraw(t *testing.T) {
	w := newWorld()
	id := w.openMarket(pathA, tCfg())

	_, err := w.supply(tLender, id, 0, 0)
	wantErr(t, "zero supply", err, ErrZeroAmount)
	_, err = w.supply(tLender, id, 99, 0)
	wantOK(t, "tiny supply", err) // 99 ugnot -> 99e6 shares: allowed
	before := w.view(id, tLender, tBorrow, tLiq)

	// minShares slippage: first deposit mints assets * 1e6 shares.
	_, err = w.supply(tBorrow, id, 1_000_000_000, 1_000_000_000_000_000+1)
	wantErr(t, "minShares", err, ErrSlippage)
	wantTrue(t, "failed supply changed nothing", w.view(id, tLender, tBorrow, tLiq) == before)

	shares, err := w.supply(tBorrow, id, 1_000_000_000, 0)
	wantOK(t, "supply", err)
	wantTrue(t, "shares proportional to assets (virtual-share rate)", shares > 0)
	ms, _ := w.e.getMarket(id)
	wantU(t, "supply assets", ms.M.TotalSupplyAssets, 1_000_000_099)
	wantU(t, "cash", ms.Cash, 1_000_000_099)
	wantU(t, "totalCash", w.e.totalCash, 1_000_000_099)
	checkAll(t, w)

	// Withdraw with a maxShares cap that is too low, then exact.
	need, err := pcribb.SharesForSupplyWithdraw(ms.M, 100_000_000)
	wantOK(t, "quote", err)
	_, err = w.e.withdraw(w.env(tBorrow), id, 100_000_000, need-1)
	wantErr(t, "maxShares", err, ErrSlippage)
	burned, err := w.e.withdraw(w.env(tBorrow), id, 100_000_000, need)
	wantOK(t, "withdraw", err)
	wantU(t, "burned", burned, need)
	wantU(t, "paid out", w.bank.paid[tBorrow], 100_000_000)
	ms, _ = w.e.getMarket(id)
	wantU(t, "cash after withdraw", ms.Cash, 900_000_099)
	checkAll(t, w)

	// Zero, unknown, over-withdraw of shares, no position.
	_, err = w.e.withdraw(w.env(tBorrow), id, 0, maxU64)
	wantErr(t, "zero withdraw", err, ErrZeroAmount)
	_, err = w.e.withdraw(w.env(tLiq), id, 1, maxU64)
	wantErr(t, "no shares", err, ErrInsufficientShares)
	_, err = w.e.withdraw(w.env(tBorrow), 99, 1, maxU64)
	wantErr(t, "unknown market", err, ErrUnknownMarket)
	_, err = w.e.withdraw(w.env(tBorrow), id, 5_000_000_000, maxU64)
	wantErr(t, "more than market liquidity", err, ErrInsufficientLiquidity)
}

func TestWithdrawLimitedByLiquidity(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id) // 1.4e8 borrowed of 1e9 supplied
	ms, _ := w.e.getMarket(id)
	wantU(t, "liquidity", pcribb.AvailableLiquidity(ms.M), 860_000_000)
	wantU(t, "cash equals liquidity before interest", ms.Cash, 860_000_000)
	_, err := w.e.withdraw(w.env(tLender), id, 860_000_001, maxU64)
	wantErr(t, "borrowed funds are not withdrawable", err, ErrInsufficientLiquidity)
	_, err = w.e.withdraw(w.env(tLender), id, 860_000_000, maxU64)
	wantOK(t, "withdraw all available liquidity", err)
	checkAll(t, w)
}

func TestInterestAccrualRepayAndLenderExit(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)

	// 1000 blocks later (Milestone 01 numbers, cross-checked in Python):
	// interest 754, reserve fee 75, lender share 679.
	w.height = 1100
	debtDue := uint64(140_000_754)

	// Dust rule: leaving less than MinDebtAssets (1000) is rejected.
	_, err := w.repay(tBorrow, id, debtDue-500)
	wantErr(t, "debt dust rejected", err, ErrDebtDust)

	// Excess repayment: the surplus is refunded, only the debt is applied.
	paidBefore := w.bank.paid[tBorrow]
	applied, err := w.repay(tBorrow, id, debtDue+12_345)
	wantOK(t, "full repay", err)
	wantU(t, "applied exactly the debt", applied, debtDue)
	wantU(t, "excess refunded", w.bank.paid[tBorrow]-paidBefore, 12_345)
	ms, _ := w.e.getMarket(id)
	wantU(t, "borrow assets cleared", ms.M.TotalBorrowAssets, 0)
	wantU(t, "borrow shares cleared", ms.M.TotalBorrowShares, 0)
	wantU(t, "lender interest", ms.M.TotalSupplyAssets, 1_000_000_679)
	wantU(t, "reserves", ms.M.TotalReserves, 75)
	wantU(t, "cash", ms.Cash, 1_000_000_754)
	wantU(t, "position debt gone", w.e.getPos(id, tBorrow).BorrowShares, 0)
	checkAll(t, w)

	// No debt left: further repayment is rejected (and would be refunded).
	_, err = w.repay(tBorrow, id, 1000)
	wantErr(t, "no debt", err, ErrNoDebt)

	// The lender exits with principal plus interest and no more than that.
	lender := w.e.getPos(id, tLender)
	claim, err := pcribb.AssetsForSupplyShares(ms.M, lender.SupplyShares)
	wantOK(t, "claim", err)
	wantU(t, "lender claim", claim, 1_000_000_678)
	_, err = w.e.withdraw(w.env(tLender), id, claim+1, maxU64)
	wantErr(t, "cannot withdraw more than shares are worth", err, ErrInsufficientShares)
	_, err = w.e.withdraw(w.env(tLender), id, claim, lender.SupplyShares)
	wantOK(t, "lender exit", err)
	ms, _ = w.e.getMarket(id)
	wantU(t, "reserves remain as cash", ms.M.TotalReserves, 75)
	wantTrue(t, "remaining cash is reserves plus dust", ms.Cash == ms.M.TotalReserves+ms.M.TotalSupplyAssets)
	checkAll(t, w)
}

func TestPartialRepay(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)

	applied, err := w.repay(tBorrow, id, 100_000_000)
	wantOK(t, "partial", err)
	wantU(t, "applied", applied, 100_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "borrow assets", ms.M.TotalBorrowAssets, 40_000_000)
	wantU(t, "borrow shares", ms.M.TotalBorrowShares, 40_000_000_000_000)
	wantU(t, "cash", ms.Cash, 960_000_000)
	checkAll(t, w)

	// Leaves 500 (< MinDebtAssets): rejected. Leaves exactly 1000: allowed.
	_, err = w.repay(tBorrow, id, 40_000_000-500)
	wantErr(t, "dust", err, ErrDebtDust)
	_, err = w.repay(tBorrow, id, 40_000_000-1000)
	wantOK(t, "leaves exactly min debt", err)
	ms, _ = w.e.getMarket(id)
	wantU(t, "remaining debt", ms.M.TotalBorrowAssets, 1000)
	checkAll(t, w)

	_, err = w.repay(tBorrow, id, 0)
	wantErr(t, "zero repay", err, ErrZeroAmount)
	_, err = w.repay(tLender, id, 1000)
	wantErr(t, "repay without debt", err, ErrNoDebt)
}

// ===========================================================================
// B4. Collateral
// ===========================================================================

func TestDepositCollateral(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	ms, _ := w.e.getMarket(id)
	wantU(t, "market collateral", ms.TotalCollateral, 100_000_000)
	wantU(t, "position collateral", w.e.getPos(id, tBorrow).CollateralAmount, 100_000_000)
	wantU(t, "realm token balance", tok.bal[tSelf], 100_000_000)

	wantErr(t, "zero deposit", w.e.depositCollateral(w.env(tBorrow), id, 0), ErrZeroAmount)

	// No allowance -> TransferFrom fails -> nothing credited.
	before := w.view(id, tBorrow, tLender, tLiq)
	tok.bal[tBorrow] += 5000
	wantErr(t, "no allowance", w.e.depositCollateral(w.env(tBorrow), id, 5000), ErrTokenTransferFailed)
	wantTrue(t, "unchanged", w.view(id, tBorrow, tLender, tLiq) == before)

	// Token reports failure.
	tok.allow[tBorrow] += 5000
	tok.failTransferFrom = true
	wantErr(t, "failing token", w.e.depositCollateral(w.env(tBorrow), id, 5000), ErrTokenTransferFailed)
	wantTrue(t, "unchanged after failing token", w.view(id, tBorrow, tLender, tLiq) == before)
	tok.failTransferFrom = false

	// Fee-on-transfer token: received amount differs from the request.
	tok.feeBps = 100
	wantErr(t, "fee-on-transfer rejected", w.e.depositCollateral(w.env(tBorrow), id, 5000), ErrTokenDeltaMismatch)
	wantTrue(t, "nothing credited", w.view(id, tBorrow, tLender, tLiq) == before)
	tok.feeBps = 0
	// (The fake token moved balances before the engine rejected; on chain the
	// entry point panics and the VM reverts that movement - an assumption.)

	// Unknown market and registry problems.
	wantErr(t, "unknown market", w.e.depositCollateral(w.env(tBorrow), 99, 1), ErrUnknownMarket)
	delete(w.toks, pathA)
	wantErr(t, "token no longer registered", w.e.depositCollateral(w.env(tBorrow), id, 1), ErrTokenNotRegistered)
	w.toks[pathA] = tok
	tok.decimals = 18
	wantErr(t, "token decimals changed", w.e.depositCollateral(w.env(tBorrow), id, 1), ErrTokenDecimals)
	tok.decimals = 6
}

func TestWithdrawCollateral(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	// Borrow 1e8 against 1e8 collateral units (value 2e8, threshold power 1.6e8).
	_, err := w.e.borrow(w.env(tBorrow), id, 100_000_000, maxU64)
	wantOK(t, "borrow", err)

	before := w.view(id, tBorrow, tLender, tLiq)
	wantErr(t, "more than owned", w.e.withdrawCollateral(w.env(tBorrow), id, 100_000_001), ErrInsufficientCollateral)
	// Remaining 6e7 units -> value 1.2e8 -> power 9.6e7 < debt 1e8.
	wantErr(t, "unhealthy after withdrawal", w.e.withdrawCollateral(w.env(tBorrow), id, 40_000_000), ErrUnhealthyAfterWithdraw)
	wantTrue(t, "rejections changed nothing", w.view(id, tBorrow, tLender, tLiq) == before)
	wantErr(t, "zero", w.e.withdrawCollateral(w.env(tBorrow), id, 0), ErrZeroAmount)

	// Remaining 7e7 -> value 1.4e8 -> power 1.12e8 >= 1e8.
	wantOK(t, "healthy withdrawal", w.e.withdrawCollateral(w.env(tBorrow), id, 30_000_000))
	wantU(t, "position collateral", w.e.getPos(id, tBorrow).CollateralAmount, 70_000_000)
	wantU(t, "token returned", tok.bal[tBorrow], 30_000_000)
	wantU(t, "realm token balance", tok.bal[tSelf], 70_000_000)
	checkAll(t, w)

	// A position with no debt can withdraw everything.
	w.deposit(pathA, id, tBorrow2, 1_000)
	wantOK(t, "full withdrawal without debt", w.e.withdrawCollateral(w.env(tBorrow2), id, 1_000))
	wantU(t, "position removed", w.e.getPos(id, tBorrow2).CollateralAmount, 0)

	// Paused markets block collateral withdrawal; stale oracle blocks it too.
	wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))
	wantErr(t, "paused", w.e.withdrawCollateral(w.env(tBorrow), id, 1), ErrMarketPaused)
	wantOK(t, "unpause", w.e.setPaused(w.env(tAdmin), id, false))
	w.height += 1001
	wantErr(t, "stale oracle", w.e.withdrawCollateral(w.env(tBorrow), id, 1), ErrOracleStale)
	checkAll(t, w)
}

// ===========================================================================
// B5. Borrowing
// ===========================================================================

func TestBorrow(t *testing.T) {
	w, id := fullSetup()
	before := w.view(id, tBorrow, tLender, tLiq)

	_, err := w.e.borrow(w.env(tBorrow), id, 0, maxU64)
	wantErr(t, "zero borrow", err, ErrZeroAmount)
	_, err = w.e.borrow(w.env(tBorrow), id, 140_000_001, maxU64)
	wantErr(t, "beyond collateral capacity", err, ErrExceedsBorrowCapacity)
	_, err = w.e.borrow(w.env(tBorrow), id, 140_000_000, 140_000_000_000_000-1)
	wantErr(t, "maxDebtShares", err, ErrSlippage)
	_, err = w.e.borrow(w.env(tBorrow2), id, 500, maxU64)
	wantErr(t, "no collateral", err, ErrExceedsBorrowCapacity)
	wantTrue(t, "rejections changed nothing", w.view(id, tBorrow, tLender, tLiq) == before)

	shares, err := w.e.borrow(w.env(tBorrow), id, 140_000_000, 140_000_000_000_000)
	wantOK(t, "borrow at exactly max LTV", err)
	wantU(t, "debt shares", shares, 140_000_000_000_000)
	wantU(t, "paid to borrower", w.bank.paid[tBorrow], 140_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "cash", ms.Cash, 860_000_000)
	wantU(t, "totalCash", w.e.totalCash, 860_000_000)
	checkAll(t, w)

	// Collateral capacity is the cap even when liquidity exists.
	_, err = w.e.borrow(w.env(tBorrow), id, 1, maxU64)
	wantErr(t, "no more capacity", err, ErrExceedsBorrowCapacity)

	// Borrowing below the market minimum debt is rejected.
	w.deposit(pathA, id, tBorrow2, 10_000)
	_, err = w.e.borrow(w.env(tBorrow2), id, 500, maxU64)
	wantErr(t, "below min debt", err, ErrDebtBelowMin)

	// Insufficient liquidity even though collateral allows it.
	w.deposit(pathA, id, tBorrow2, 10_000_000_000)
	_, err = w.e.borrow(w.env(tBorrow2), id, 900_000_000, maxU64)
	wantErr(t, "liquidity", err, ErrInsufficientLiquidity)

	// Paused / stale oracle.
	wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))
	_, err = w.e.borrow(w.env(tBorrow2), id, 5000, maxU64)
	wantErr(t, "paused", err, ErrMarketPaused)
	wantOK(t, "unpause", w.e.setPaused(w.env(tAdmin), id, false))
	w.height += 1001
	_, err = w.e.borrow(w.env(tBorrow2), id, 5000, maxU64)
	wantErr(t, "stale oracle", err, ErrOracleStale)
	checkAll(t, w)
}

func TestPausedMarketBehaviour(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)
	wantOK(t, "pause", w.e.setPaused(w.env(tAdmin), id, true))

	_, err := w.supply(tLender, id, 1000, 0)
	wantErr(t, "supply blocked", err, ErrMarketPaused)
	_, err = w.e.borrow(w.env(tBorrow), id, 1000, maxU64)
	wantErr(t, "borrow blocked", err, ErrMarketPaused)
	w.fundToken(pathA, tBorrow, 10)
	wantErr(t, "deposit collateral blocked", w.e.depositCollateral(w.env(tBorrow), id, 10), ErrMarketPaused)
	wantErr(t, "withdraw collateral blocked", w.e.withdrawCollateral(w.env(tBorrow), id, 10), ErrMarketPaused)

	// Repay stays available, lenders may exit available liquidity.
	_, err = w.repay(tBorrow, id, 10_000_000)
	wantOK(t, "repay allowed while paused", err)
	_, err = w.e.withdraw(w.env(tLender), id, 1_000_000, maxU64)
	wantOK(t, "lender withdrawal allowed while paused", err)

	// Liquidation is allowed while paused (protects solvency) with a valid oracle.
	w.price(id, 1_700_000_000_000)
	w.price(id, 1_360_000_000_000) // two in-band (<=20%) steps; debt 1.3e8 > threshold power 1.088e8
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "liquidation allowed while paused", err)
	checkAll(t, w)
}

// ===========================================================================
// B6. Liquidation
// ===========================================================================

func TestLiquidationPartial(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)
	tok := w.toks[pathA]
	before := w.view(id, tBorrow, tLender, tLiq)

	// Healthy at the original price: rejected by Milestone 01's CalcLiquidation.
	_, _, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantErr(t, "healthy position", err, pcribb.ErrPositionHealthy)
	wantTrue(t, "rejection changed nothing", w.view(id, tBorrow, tLender, tLiq) == before)

	// -15% (inside the 20% band): collateral value 1.7e8, threshold power 1.36e8 < debt 1.4e8.
	w.price(id, 1_700_000_000_000)

	_, _, err = w.e.liquidate(w.env(tLiq), id, tBorrow, 0, 0)
	wantErr(t, "zero attached", err, ErrZeroAmount)
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 43_235_295)
	wantErr(t, "minCollateralOut", err, ErrSlippage)
	_, _, err = w.liquidate(tLiq, id, tLender, 1_000_000_000, 0)
	wantErr(t, "borrower without debt", err, pcribb.ErrNoDebt)

	// The liquidator offers 1e9 but the close factor caps the repayment at 50%.
	repaid, seized, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 43_235_294)
	wantOK(t, "liquidate", err)
	wantU(t, "repaid (close factor 50%)", repaid, 70_000_000)
	wantU(t, "seized incl. 5% bonus", seized, 43_235_294)
	wantU(t, "unused GNOT refunded", w.bank.paid[tLiq], 930_000_000)
	wantU(t, "liquidator received collateral", tok.bal[tLiq], 43_235_294)
	pos := w.e.getPos(id, tBorrow)
	wantU(t, "borrower collateral", pos.CollateralAmount, 56_764_706)
	wantU(t, "borrower debt shares", pos.BorrowShares, 70_000_000_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "market borrow", ms.M.TotalBorrowAssets, 70_000_000)
	wantU(t, "cash", ms.Cash, 930_000_000)
	wantU(t, "no bad debt", ms.BadDebtAssets, 0)
	checkAll(t, w)

	// The liquidation restored health: a second attempt is rejected.
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantErr(t, "healthy again", err, pcribb.ErrPositionHealthy)
}

func TestLiquidationDustRule(t *testing.T) {
	w := newWorld()
	cfg := tCfg()
	cfg.MinDebtAssets = 100_000_000 // a 50% liquidation of 1.4e8 would leave 7e7 < 1e8
	id := w.openMarket(pathB, cfg)
	_, err := w.supply(tLender, id, 1_000_000_000, 0)
	wantOK(t, "supply", err)
	w.deposit(pathB, id, tBorrow, 100_000_000)
	_, err = w.e.borrow(w.env(tBorrow), id, 140_000_000, maxU64)
	wantOK(t, "borrow", err)
	w.price(id, 1_700_000_000_000)

	repaid, seized, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "dust-clearing liquidation", err)
	wantU(t, "whole debt repaid", repaid, 140_000_000)
	wantU(t, "seized", seized, 86_470_588)
	wantU(t, "debt shares cleared", w.e.getPos(id, tBorrow).BorrowShares, 0)
	ms, _ := w.e.getMarket(id)
	wantU(t, "market borrow cleared", ms.M.TotalBorrowAssets, 0)
	wantU(t, "refund", w.bank.paid[tLiq], 860_000_000)
	checkAll(t, w)
}

// badDebtScenario drives a borrower to complete collateral exhaustion with two
// liquidations after a 49% price crash (three allowed -20% steps).
func badDebtScenario(t *testing.T, reserves uint64) (*world, uint64) {
	w, id := fullSetup()
	w.borrowMax(id)
	if reserves > 0 {
		w.injectReserves(id, reserves)
	}
	w.price(id, 1_600_000_000_000)
	w.price(id, 1_280_000_000_000)
	w.price(id, 1_024_000_000_000)
	r1, s1, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "first liquidation", err)
	wantU(t, "first repaid", r1, 70_000_000)
	wantU(t, "first seized", s1, 71_777_343)
	r2, s2, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantOK(t, "second liquidation", err)
	wantU(t, "second repaid (limited by remaining collateral value)", r2, 27_523_809)
	wantU(t, "second seized (all remaining collateral)", s2, 28_222_657)
	return w, id
}

func TestBadDebtWithoutReserves(t *testing.T) {
	w, id := badDebtScenario(t, 0)
	ms, _ := w.e.getMarket(id)
	wantU(t, "bad debt recorded", ms.BadDebtAssets, 42_476_191)
	wantU(t, "reserves absorbed nothing", ms.ReserveAbsorbed, 0)
	wantU(t, "lender claims written down", ms.M.TotalSupplyAssets, 957_523_809)
	wantU(t, "borrow assets cleared", ms.M.TotalBorrowAssets, 0)
	wantU(t, "borrow shares cleared", ms.M.TotalBorrowShares, 0)
	wantU(t, "cash unchanged by the write-off", ms.Cash, 957_523_809)
	wantTrue(t, "borrower position closed", w.e.getPos(id, tBorrow) == pcribb.Position{})
	wantU(t, "market collateral", ms.TotalCollateral, 0)
	wantU(t, "liquidator got all collateral", w.toks[pathA].bal[tLiq], 100_000_000)
	checkAll(t, w)

	// Impaired market: no new supply, borrowing or collateral; lenders may exit.
	_, err := w.supply(tLender, id, 1000, 0)
	wantErr(t, "supply blocked", err, ErrMarketImpaired)
	_, err = w.e.borrow(w.env(tBorrow2), id, 1000, maxU64)
	wantErr(t, "borrow blocked", err, ErrMarketImpaired)
	w.fundToken(pathA, tBorrow2, 10)
	wantErr(t, "deposit blocked", w.e.depositCollateral(w.env(tBorrow2), id, 10), ErrMarketImpaired)
	lender := w.e.getPos(id, tLender)
	claim, err := pcribb.AssetsForSupplyShares(ms.M, lender.SupplyShares)
	wantOK(t, "claim", err)
	wantU(t, "lender claim reflects the loss", claim, 957_523_809)
	_, err = w.e.withdraw(w.env(tLender), id, claim, lender.SupplyShares)
	wantOK(t, "lender exit from impaired market", err)
	checkAll(t, w)
}

func TestBadDebtAbsorbedByReserves(t *testing.T) {
	w, id := badDebtScenario(t, 50_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "no unabsorbed bad debt", ms.BadDebtAssets, 0)
	wantU(t, "reserves absorbed the whole loss", ms.ReserveAbsorbed, 42_476_191)
	wantU(t, "reserves left", ms.M.TotalReserves, 7_523_809)
	wantU(t, "lender claims untouched", ms.M.TotalSupplyAssets, 1_000_000_000)
	wantU(t, "borrow cleared", ms.M.TotalBorrowAssets, 0)
	checkAll(t, w)
	_, err := w.supply(tLender, id, 1000, 0)
	wantOK(t, "market is not impaired", err)
}

func TestBadDebtReservesInsufficient(t *testing.T) {
	w, id := badDebtScenario(t, 10_000_000)
	ms, _ := w.e.getMarket(id)
	wantU(t, "reserves absorbed what they had", ms.ReserveAbsorbed, 10_000_000)
	wantU(t, "reserves exhausted", ms.M.TotalReserves, 0)
	wantU(t, "remainder is bad debt", ms.BadDebtAssets, 32_476_191)
	wantU(t, "lenders bear only the remainder", ms.M.TotalSupplyAssets, 967_523_809)
	wantTrue(t, "market impaired", ms.BadDebtAssets > 0)
	checkAll(t, w)
}

// ===========================================================================
// B7. Isolation and global solvency
// ===========================================================================

func TestCrossMarketIsolationAndGlobalSolvency(t *testing.T) {
	w, id1 := fullSetup()
	w.borrowMax(id1)
	id2 := w.openMarket(pathB, tCfg())
	lender2 := address("g1lender2")
	_, err := w.supply(lender2, id2, 500_000_000, 0)
	wantOK(t, "supply market 2", err)
	w.deposit(pathB, id2, tBorrow2, 50_000_000)
	_, err = w.e.borrow(w.env(tBorrow2), id2, 60_000_000, maxU64)
	wantOK(t, "borrow market 2", err)
	checkAll(t, w)
	wantU(t, "totalCash is the sum over markets", w.e.totalCash, 860_000_000+440_000_000)

	m1, _ := w.e.getMarket(id1)
	p1 := w.view(id1, tLender, tBorrow, tLiq)

	// Market B cannot pay out more than market B's own liquidity, although the
	// realm holds plenty of ugnot belonging to market A.
	wantTrue(t, "realm holds more than market 2 cash", w.bank.balance > 440_000_000)
	_, err = w.e.withdraw(w.env(lender2), id2, 440_000_001, maxU64)
	wantErr(t, "market 2 liquidity only", err, ErrInsufficientLiquidity)
	// Positions are per market: shares and collateral of A are worthless in B.
	_, err = w.e.withdraw(w.env(tLender), id2, 1000, maxU64)
	wantErr(t, "market 1 lender has no shares in market 2", err, ErrInsufficientShares)
	wantErr(t, "market 1 collateral is not usable in market 2", w.e.withdrawCollateral(w.env(tBorrow), id2, 1), ErrInsufficientCollateral)
	_, err = w.e.borrow(w.env(tBorrow), id2, 5000, maxU64)
	wantErr(t, "market 1 collateral gives no borrowing power in market 2", err, ErrExceedsBorrowCapacity)

	// Crash and exhaust market 2 completely.
	w.price(id2, 1_600_000_000_000)
	w.price(id2, 1_280_000_000_000)
	w.price(id2, 1_024_000_000_000)
	for i := 0; i < 10 && w.e.getPos(id2, tBorrow2).CollateralAmount > 0; i++ {
		_, _, err = w.liquidate(tLiq, id2, tBorrow2, 1_000_000_000, 0)
		wantOK(t, "liquidate market 2", err)
	}
	wantU(t, "market 2 collateral exhausted", w.e.getPos(id2, tBorrow2).CollateralAmount, 0)
	m2, _ := w.e.getMarket(id2)
	wantTrue(t, "market 2 impaired", m2.BadDebtAssets > 0)

	// Market 1 is untouched and fully operational.
	m1After, _ := w.e.getMarket(id1)
	wantTrue(t, "market 1 state identical", m1After == m1)
	wantTrue(t, "market 1 positions identical", w.e.getPos(id1, tLender) == p1.p1 && w.e.getPos(id1, tBorrow) == p1.p2)
	_, err = w.supply(tLender, id1, 1000, 0)
	wantOK(t, "market 1 still accepts supply", err)
	checkAll(t, w)

	// Backing shortfall blocks outgoing transfers.
	saved := w.bank.balance
	w.bank.balance = w.e.totalCash - 1
	_, err = w.e.withdraw(w.env(tLender), id1, 1000, maxU64)
	wantErr(t, "realm balance below accounted cash", err, ErrSolvency)
	w.bank.balance = saved
	checkAll(t, w)
}

func TestRawBalanceDonationDoesNotMoveSharePrice(t *testing.T) {
	w := newWorld()
	id := w.openMarket(pathA, tCfg())
	_, err := w.supply(tLender, id, 1, 0)
	wantOK(t, "attacker supplies 1 ugnot", err)
	w.bank.balance += 1_000_000_000_000 // raw transfer to the realm address: not accounted
	wantU(t, "accounted cash ignores raw balance", w.e.totalCash, 1)

	victimShares, err := w.supply(tBorrow, id, 1_000_000, 0)
	wantOK(t, "victim", err)
	ms, _ := w.e.getMarket(id)
	out, err := pcribb.AssetsForSupplyShares(ms.M, victimShares)
	wantOK(t, "victim claim", err)
	wantU(t, "victim loses nothing", out, 1_000_000)
	// And minShares gives the depositor a hard floor regardless.
	_, err = w.supply(tLender, id, 1_000_000, 1<<62)
	wantErr(t, "minShares floor", err, ErrSlippage)
	checkAll(t, w)
}

// ===========================================================================
// B8. External-call failure atomicity and reentrancy
// ===========================================================================

func TestFailedNativeTransfersLeaveNoPartialState(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)
	w.deposit(pathA, id, tBorrow2, 100_000_000)

	before := w.view(id, tLender, tBorrow, tBorrow2)

	w.bank.failSend = true
	_, err := w.e.withdraw(w.env(tLender), id, 1_000_000, maxU64)
	wantErr(t, "withdraw send fails", err, ErrNativeSendFailed)
	wantTrue(t, "withdraw rolled back", w.view(id, tLender, tBorrow, tBorrow2) == before)

	_, err = w.e.borrow(w.env(tBorrow2), id, 100_000_000, maxU64)
	wantErr(t, "borrow send fails", err, ErrNativeSendFailed)
	wantTrue(t, "borrow rolled back", w.view(id, tLender, tBorrow, tBorrow2) == before)

	// Repay: the refund fails after the debt was applied; everything is restored.
	_, err = w.repay(tBorrow, id, 140_000_000+5_000)
	wantErr(t, "repay refund fails", err, ErrNativeSendFailed)
	wantTrue(t, "repay rolled back", w.view(id, tLender, tBorrow, tBorrow2) == before)
	w.bank.failSend = false
	checkAll(t, w)

	// The same operations succeed once sending works (nothing was left half-done).
	_, err = w.e.borrow(w.env(tBorrow2), id, 100_000_000, maxU64)
	wantOK(t, "borrow succeeds afterwards", err)
	checkAll(t, w)
}

func TestFailedTokenTransfersLeaveNoPartialState(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)
	tok := w.toks[pathA]
	w.deposit(pathA, id, tBorrow2, 1_000_000)

	before := w.view(id, tBorrow, tBorrow2, tLiq)

	// Collateral withdrawal: token transfer fails, or misreports its balance change.
	tok.failTransfer = true
	wantErr(t, "withdraw collateral transfer fails", w.e.withdrawCollateral(w.env(tBorrow2), id, 1_000_000), ErrTokenTransferFailed)
	wantTrue(t, "rolled back", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	tok.failTransfer = false
	tok.extraDebit = 7
	wantErr(t, "outgoing delta mismatch", w.e.withdrawCollateral(w.env(tBorrow2), id, 1_000_000), ErrTokenDeltaMismatch)
	wantTrue(t, "rolled back after delta mismatch", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	tok.extraDebit = 0
	// Emulate the VM reverting the fake token's movement (on chain the entry point panics).
	tok.bal[tSelf] += 1_000_007
	tok.bal[tBorrow2] -= 1_000_000

	// Liquidation: collateral transfer fails.
	w.price(id, 1_700_000_000_000)
	before = w.view(id, tBorrow, tBorrow2, tLiq) // the price moved; re-baseline
	tok.failTransfer = true
	_, _, err := w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantErr(t, "liquidation token transfer fails", err, ErrTokenTransferFailed)
	wantTrue(t, "liquidation rolled back", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	tok.failTransfer = false

	// Liquidation: native refund fails after the collateral was sent. The engine
	// restores ITS state; the fake token's movement is not undone here - on chain
	// the entry point panics and the VM must revert it (assumption).
	w.bank.failSend = true
	_, _, err = w.liquidate(tLiq, id, tBorrow, 1_000_000_000, 0)
	wantErr(t, "liquidation refund fails", err, ErrNativeSendFailed)
	wantTrue(t, "engine state restored", w.view(id, tBorrow, tBorrow2, tLiq) == before)
	w.bank.failSend = false
}

func TestReentrancyIsRejected(t *testing.T) {
	w, id := fullSetup()
	tok := w.toks[pathA]
	w.fundToken(pathA, tBorrow2, 2_000)
	w.reentryMarketID = id

	// During an incoming TransferFrom.
	tok.reentryMode = 1
	w.reentryErrors = nil
	wantOK(t, "deposit completes", w.e.depositCollateral(w.env(tBorrow2), id, 1_000))
	wantU(t, "probe ran", uint64(len(w.reentryErrors)), 8)
	for i := 0; i < len(w.reentryErrors); i++ {
		wantErr(t, "reentrant call during TransferFrom", w.reentryErrors[i], ErrReentrant)
	}
	wantTrue(t, "lock released afterwards", !w.e.locked)

	// During an outgoing Transfer.
	w.reentryErrors = nil
	tok.reentryMode = 2
	wantOK(t, "withdraw completes", w.e.withdrawCollateral(w.env(tBorrow2), id, 1_000))
	wantU(t, "probe ran again", uint64(len(w.reentryErrors)), 8)
	for i := 0; i < len(w.reentryErrors); i++ {
		wantErr(t, "reentrant call during Transfer", w.reentryErrors[i], ErrReentrant)
	}

	// A failing operation releases the lock too.
	_, err := w.supply(tLender, id, 1000, maxU64)
	wantErr(t, "slippage failure", err, ErrSlippage)
	_, err = w.supply(tLender, id, 1000, 0)
	wantOK(t, "next call works", err)
	checkAll(t, w)
}

// ===========================================================================
// B9. Invariant checks detect corruption
// ===========================================================================

func TestInvariantCheckDetectsTampering(t *testing.T) {
	w, id := fullSetup()
	w.borrowMax(id)
	ms, _ := w.e.getMarket(id)
	wantOK(t, "baseline", checkMarket(ms))

	bad := ms
	bad.M.Config.LtvBps = 6000 // risk parameters silently changed
	wantErr(t, "config change detected", checkMarket(bad), ErrInvariant)
	bad = ms
	bad.Cash++ // cash not matching claims
	wantErr(t, "cash mismatch detected", checkMarket(bad), ErrInvariant)
	bad = ms
	bad.M.TotalBorrowAssets = bad.M.TotalSupplyAssets + bad.M.TotalReserves + 1
	wantErr(t, "borrow above claims detected", checkMarket(bad), ErrInvariant)
}

// ===========================================================================
// C. External Onyx integration tests - NOT WRITTEN
// ===========================================================================
// The following require things that did not exist in the authoring
// environment and are deliberately not simulated:
//   - a verified GRC20 adapter for the real Onyx registry/token API;
//   - a deployed realm: crossing wrappers (actions.gno), chain/banker coin
//     movement (OriginSend, SendCoins, GetCoin), chain/runtime.ChainHeight;
//   - GnoVM transaction rollback after a panic inside a crossing call.
// Mock-token tests above do not prove production token compatibility.
