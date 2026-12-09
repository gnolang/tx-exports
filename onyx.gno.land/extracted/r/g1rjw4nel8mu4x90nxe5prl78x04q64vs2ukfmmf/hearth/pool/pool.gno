// Package pool is the Hearth money market: an over-collateralized lending
// pool for native GNOT and any GRC20 token registered in grc20reg.
//
// Suppliers deposit assets and earn interest. Every supplied asset with a
// non-zero collateral factor counts as collateral, against which accounts
// may borrow any listed asset. Interest accrues per second following a
// kinked rate model (see gno.land/p/.../lendmath). Accounts whose health
// factor falls below 1.00 can be liquidated: a liquidator repays up to half
// of one debt and receives the borrower's collateral plus a bonus.
//
// Native GNOT is moved with -send on SupplyNative / RepayNative /
// LiquidateNative. GRC20 assets need an Approve on the token realm first,
// then Supply / Repay / Liquidate pull the tokens with TransferFrom.
//
// Other realms can integrate the GRC20 entrypoints directly: the caller
// realm's own address is the account.
package pool

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"

	lm "gno.land/p/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/lendmath"
	"gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/oracle"
)

const (
	PkgPath        = "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/pool"
	NativeKey      = "ugnot"
	CloseFactorBps = int64(5_000)
	// Debts at or below this many base units can be liquidated in full.
	DustThreshold = int64(1_000)
	activitySize  = 40
)

var (
	Admin = ownable.NewWithAddress("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")

	markets     []*Market
	marketByKey = avl.NewTree() // key -> *Market
	accounts    = avl.NewTree() // address -> *Account

	// MaxPriceAge is how old (seconds) an oracle price may be before
	// borrows, withdrawals and liquidations refuse to use it.
	MaxPriceAge = int64(3 * 24 * 60 * 60)

	totalTxs int64
	activity []Activity
)

// Market holds the state and risk parameters of one listed asset.
type Market struct {
	ID       int
	Key      string // "ugnot" or a grc20reg key such as gno.land/r/x/tok.TOK
	Name     string
	Symbol   string
	Decimals int
	Native   bool

	Cash               int64 // underlying held by the pool for this market
	TotalShares        int64 // supply shares outstanding
	TotalScaledBorrows int64 // borrows in index units
	BorrowIndex        int64 // lm.IndexScale based
	Reserves           int64
	LastAccrual        int64

	CollateralFactorBps int64
	LiqThresholdBps     int64
	LiqBonusBps         int64
	ReserveFactorBps    int64
	Model               lm.RateModel
	SupplyCap           int64 // 0 = unlimited
	BorrowCap           int64 // 0 = unlimited
	Paused              bool
}

// Account is a user's (or realm's) position across all markets.
type Account struct {
	Addr      address
	Supply    []int64 // supply shares per market id
	Borrow    []int64 // scaled debt per market id
	FirstSeen int64
	Txs       int64
}

type Activity struct {
	Time   int64
	Kind   string
	User   address
	Symbol string
	Amount int64
}

func init(cur realm) {
	listMarket(NativeKey, "GNOT", "GNOT", 6, true,
		7_000, 7_800, 700, 1_000,
		lm.RateModel{BaseBps: 100, Slope1Bps: 600, Slope2Bps: 12_000, KinkBps: 7_500})
	listGRC20("gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/husd.HUSD",
		8_000, 8_600, 400, 1_000,
		lm.RateModel{BaseBps: 0, Slope1Bps: 800, Slope2Bps: 10_000, KinkBps: 8_500})
	listGRC20("gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/hlum.HLUM",
		5_500, 6_500, 1_000, 2_000,
		lm.RateModel{BaseBps: 200, Slope1Bps: 1_500, Slope2Bps: 20_000, KinkBps: 6_500})
}

// ---------------------------------------------------------------------------
// Market math

func (m *Market) totalBorrows() int64 {
	if m.TotalScaledBorrows == 0 {
		return 0
	}
	return lm.ScaleUp(m.TotalScaledBorrows, m.BorrowIndex)
}

func (m *Market) totalAssets() int64 {
	v := m.Cash + m.totalBorrows() - m.Reserves
	if v < 0 {
		return 0
	}
	return v
}

func (m *Market) utilization() int64 {
	return lm.Utilization(m.Cash, m.totalBorrows(), m.Reserves)
}

func (m *Market) accrue() {
	now := time.Now().Unix()
	dt := now - m.LastAccrual
	if dt <= 0 {
		return
	}
	m.LastAccrual = now
	if m.TotalScaledBorrows == 0 {
		return
	}
	before := m.totalBorrows()
	rate := m.Model.BorrowRateBps(m.utilization())
	m.BorrowIndex = lm.AccrueIndex(m.BorrowIndex, rate, dt)
	interest := m.totalBorrows() - before
	if interest > 0 {
		m.Reserves += lm.ApplyBps(interest, m.ReserveFactorBps)
	}
}

// snapshot returns an accrued copy of every market, without touching state.
func snapshot() []*Market {
	out := make([]*Market, len(markets))
	for i, m := range markets {
		c := *m
		c.accrue()
		out[i] = &c
	}
	return out
}

func accrueAll() {
	for _, m := range markets {
		m.accrue()
	}
}

// ---------------------------------------------------------------------------
// Accounts and health

func getAccount(addr address) *Account {
	v := accounts.Get(addr.String())
	if v == nil {
		return nil
	}
	a := v.(*Account)
	a.grow()
	return a
}

func mustAccount(addr address) *Account {
	a := getAccount(addr)
	if a == nil {
		a = &Account{Addr: addr, FirstSeen: time.Now().Unix()}
		a.grow()
		accounts.Set(addr.String(), a)
	}
	return a
}

func (a *Account) grow() {
	for len(a.Supply) < len(markets) {
		a.Supply = append(a.Supply, 0)
	}
	for len(a.Borrow) < len(markets) {
		a.Borrow = append(a.Borrow, 0)
	}
}

func (a *Account) supplied(m *Market) int64 {
	if a.Supply[m.ID] == 0 {
		return 0
	}
	return lm.AssetsForShares(a.Supply[m.ID], m.TotalShares, m.totalAssets())
}

func (a *Account) debt(m *Market) int64 {
	if a.Borrow[m.ID] == 0 {
		return 0
	}
	return lm.ScaleUp(a.Borrow[m.ID], m.BorrowIndex)
}

type Health struct {
	Collateral   int64 // USD (1e8) value of all supplied assets
	BorrowLimit  int64 // sum of value * collateral factor
	LiqThreshold int64 // sum of value * liquidation threshold
	Debt         int64 // USD (1e8) value of all debts
}

func (h Health) Factor() int64 { return lm.HealthFactor(h.LiqThreshold, h.Debt) }

// priceFn returns a price for a market; strict variants panic on stale data.
type priceFn func(m *Market) int64

func strictPrice(m *Market) int64 { return oracle.MustGetFresh(m.Key, MaxPriceAge) }

func viewPrice(m *Market) int64 {
	p, _, ok := oracle.GetPrice(m.Key)
	if !ok {
		return 0
	}
	return p
}

func (a *Account) health(ms []*Market, price priceFn) Health {
	var h Health
	for _, m := range ms {
		s := a.supplied(m)
		d := a.debt(m)
		if s == 0 && d == 0 {
			continue
		}
		p := price(m)
		if s > 0 {
			v := lm.ValueOf(s, p, m.Decimals)
			h.Collateral += v
			h.BorrowLimit += lm.ApplyBps(v, m.CollateralFactorBps)
			h.LiqThreshold += lm.ApplyBps(v, m.LiqThresholdBps)
		}
		if d > 0 {
			h.Debt += lm.ValueOf(d, p, m.Decimals)
		}
	}
	return h
}

// ---------------------------------------------------------------------------
// Token movement

func pullGRC20(cur realm, m *Market, from address, amount int64) {
	tok := grc20reg.MustGet(m.Key)
	checkErr(tok.RealmTeller(0, cur).TransferFrom(0, cur, from, cur.Address(), amount))
}

func push(cur realm, m *Market, to address, amount int64) {
	if amount <= 0 {
		return
	}
	if m.Native {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), to, chain.Coins{{NativeKey, amount}})
		return
	}
	tok := grc20reg.MustGet(m.Key)
	checkErr(tok.RealmTeller(0, cur).Transfer(0, cur, to, amount))
}

// nativeSent returns the ugnot attached to the current MsgCall and checks
// that the pool really received it.
//
// Two layers protect against a realm in the middle claiming coins that were
// sent to itself: exported entrypoints call runtime.AssertOriginCall()
// (directly, since it only tolerates two call frames), and the pool only
// credits ugnot that shows up in its own bank balance beyond the cash it
// already accounts for.
func nativeSent(m *Market) int64 {
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != NativeKey {
			panic("only ugnot can be sent")
		}
	}
	amount := sent.AmountOf(NativeKey)
	held := banker.NewReadonlyBanker().GetCoins(PoolAddress()).AmountOf(NativeKey)
	if held-m.Cash < amount {
		panic("sent ugnot was not received by the pool")
	}
	return amount
}

// ---------------------------------------------------------------------------
// User entrypoints

// SupplyNative deposits the ugnot sent with the transaction.
func SupplyNative(cur realm) {
	runtime.AssertOriginCall()
	m := mustMarket(NativeKey)
	amount := nativeSent(m)
	supply(m, cur.Previous().Address(), amount)
}

// Supply deposits amount of a GRC20 market. The caller must have approved the
// pool address (see PoolAddress) on the token realm.
func Supply(cur realm, key string, amount int64) {
	m := mustMarket(key)
	if m.Native {
		panic("use SupplyNative with -send for GNOT")
	}
	caller := cur.Previous().Address()
	pullGRC20(cur, m, caller, amount)
	supply(m, caller, amount)
}

func supply(m *Market, user address, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if m.Paused {
		panic("market paused")
	}
	accrueAll()
	assets := m.totalAssets()
	if m.SupplyCap > 0 && assets+amount > m.SupplyCap {
		panic("supply cap reached")
	}
	shares := lm.SharesForDeposit(amount, m.TotalShares, assets)
	if shares <= 0 {
		panic("amount too small")
	}
	a := mustAccount(user)
	a.Supply[m.ID] += shares
	m.TotalShares += shares
	m.Cash += amount
	record(a, "supply", m, amount)
}

// Withdraw redeems amount of underlying (amount <= 0 withdraws the maximum
// allowed by the account's health and the pool's cash).
func Withdraw(cur realm, key string, amount int64) {
	m := mustMarket(key)
	user := cur.Previous().Address()
	accrueAll()
	a := getAccount(user)
	if a == nil || a.Supply[m.ID] == 0 {
		panic("nothing supplied")
	}
	if amount <= 0 {
		amount = maxWithdraw(a, m, markets, strictPrice)
		if amount <= 0 {
			panic("nothing withdrawable")
		}
	}
	if amount > m.Cash {
		panic("not enough liquidity in pool")
	}
	assets := m.totalAssets()
	shares := lm.SharesForWithdraw(amount, m.TotalShares, assets)
	if shares > a.Supply[m.ID] {
		// allow withdrawing a full balance despite rounding
		if lm.AssetsForShares(a.Supply[m.ID], m.TotalShares, assets) >= amount-1 {
			shares = a.Supply[m.ID]
		} else {
			panic("withdraw exceeds balance")
		}
	}
	a.Supply[m.ID] -= shares
	m.TotalShares -= shares
	m.Cash -= amount
	if err := solvency(a); err != "" {
		// roll back before aborting so no partial state can ever be observed
		a.Supply[m.ID] += shares
		m.TotalShares += shares
		m.Cash += amount
		panic(err)
	}
	push(cur, m, user, amount)
	record(a, "withdraw", m, amount)
}

// Borrow sends amount of the market's asset to the caller against their
// collateral.
func Borrow(cur realm, key string, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	m := mustMarket(key)
	if m.Paused {
		panic("market paused")
	}
	user := cur.Previous().Address()
	accrueAll()
	if amount > m.Cash {
		panic("not enough liquidity in pool")
	}
	if m.BorrowCap > 0 && m.totalBorrows()+amount > m.BorrowCap {
		panic("borrow cap reached")
	}
	a := mustAccount(user)
	scaled := lm.ScaleDown(amount, m.BorrowIndex)
	a.Borrow[m.ID] += scaled
	m.TotalScaledBorrows += scaled
	m.Cash -= amount
	if err := solvency(a); err != "" {
		a.Borrow[m.ID] -= scaled
		m.TotalScaledBorrows -= scaled
		m.Cash += amount
		panic(err)
	}
	push(cur, m, user, amount)
	record(a, "borrow", m, amount)
}

// RepayNative repays the caller's GNOT debt with the ugnot sent; any excess
// is refunded.
func RepayNative(cur realm) {
	runtime.AssertOriginCall()
	m := mustMarket(NativeKey)
	sent := nativeSent(m)
	user := cur.Previous().Address()
	repaid := repay(m, user, user, sent, true)
	push(cur, m, user, sent-repaid)
}

// RepayNativeFor repays someone else's GNOT debt; excess is refunded to the
// payer.
func RepayNativeFor(cur realm, borrower address) {
	runtime.AssertOriginCall()
	m := mustMarket(NativeKey)
	sent := nativeSent(m)
	payer := cur.Previous().Address()
	repaid := repay(m, payer, borrower, sent, true)
	push(cur, m, payer, sent-repaid)
}

// Repay repays up to amount of the caller's debt in a GRC20 market
// (amount <= 0 repays everything). Requires an allowance.
func Repay(cur realm, key string, amount int64) {
	m := mustMarket(key)
	if m.Native {
		panic("use RepayNative with -send for GNOT")
	}
	user := cur.Previous().Address()
	accrueAll()
	a := getAccount(user)
	if a == nil {
		panic("no debt")
	}
	owed := a.debt(m)
	if amount <= 0 || amount > owed {
		amount = owed
	}
	if amount == 0 {
		panic("no debt")
	}
	pullGRC20(cur, m, user, amount)
	repay(m, user, user, amount, true)
}

// repay applies up to amount against borrower's debt and returns what was
// actually used. The caller must already hold/pull the funds.
func repay(m *Market, payer, borrower address, amount int64, log bool) int64 {
	if amount <= 0 {
		panic("amount must be positive")
	}
	accrueAll()
	a := getAccount(borrower)
	if a == nil || a.Borrow[m.ID] == 0 {
		panic("no debt")
	}
	owed := a.debt(m)
	used := amount
	var scaled int64
	if used >= owed {
		used = owed
		scaled = a.Borrow[m.ID]
	} else {
		scaled = lm.MulDiv(used, lm.IndexScale, m.BorrowIndex) // round down: borrower-safe for pool
		if scaled > a.Borrow[m.ID] {
			scaled = a.Borrow[m.ID]
		}
	}
	a.Borrow[m.ID] -= scaled
	m.TotalScaledBorrows -= scaled
	if m.TotalScaledBorrows < 0 {
		m.TotalScaledBorrows = 0
	}
	m.Cash += used
	if log {
		record(mustAccount(payer), "repay", m, used)
	}
	return used
}

// Liquidate repays up to amount of borrower's debtKey debt with the caller's
// GRC20 tokens and seizes collKey collateral (as supply shares) with a bonus.
func Liquidate(cur realm, borrower address, debtKey, collKey string, amount int64) {
	dm := mustMarket(debtKey)
	if dm.Native {
		panic("use LiquidateNative with -send for GNOT debt")
	}
	liquidator := cur.Previous().Address()
	used := liquidate(liquidator, borrower, dm, mustMarket(collKey), amount)
	pullGRC20(cur, dm, liquidator, used)
}

// LiquidateNative repays borrower's GNOT debt with the ugnot sent and seizes
// collKey collateral. Unused ugnot is refunded.
func LiquidateNative(cur realm, borrower address, collKey string) {
	runtime.AssertOriginCall()
	dm := mustMarket(NativeKey)
	sent := nativeSent(dm)
	liquidator := cur.Previous().Address()
	used := liquidate(liquidator, borrower, dm, mustMarket(collKey), sent)
	push(cur, dm, liquidator, sent-used)
}

func liquidate(liquidator, borrower address, dm, cm *Market, amount int64) int64 {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if liquidator == borrower {
		panic("cannot liquidate yourself")
	}
	accrueAll()
	a := getAccount(borrower)
	if a == nil {
		panic("unknown borrower")
	}
	h := a.health(markets, strictPrice)
	if h.Factor() >= lm.HFScale {
		panic("account is healthy")
	}
	owed := a.debt(dm)
	if owed == 0 {
		panic("borrower has no debt in this market")
	}
	maxRepay := lm.ApplyBps(owed, CloseFactorBps)
	if owed <= DustThreshold || maxRepay == 0 {
		maxRepay = owed
	}
	repayAmt := amount
	if repayAmt > maxRepay {
		repayAmt = maxRepay
	}
	dp := strictPrice(dm)
	cp := strictPrice(cm)
	seize := lm.Seize(repayAmt, dp, dm.Decimals, cp, cm.Decimals, cm.LiqBonusBps)
	avail := a.supplied(cm)
	if avail == 0 {
		panic("borrower has no collateral in this market")
	}
	if seize > avail {
		seize = avail
		repayAmt = lm.RepayForSeize(seize, cp, cm.Decimals, dp, dm.Decimals, cm.LiqBonusBps)
		if repayAmt > maxRepay {
			repayAmt = maxRepay
		}
	}
	if repayAmt <= 0 || seize <= 0 {
		panic("liquidation too small")
	}
	shares := lm.SharesForWithdraw(seize, cm.TotalShares, cm.totalAssets())
	if shares > a.Supply[cm.ID] {
		shares = a.Supply[cm.ID]
	}

	used := repay(dm, liquidator, borrower, repayAmt, false)
	a.Supply[cm.ID] -= shares
	la := mustAccount(liquidator)
	la.Supply[cm.ID] += shares
	record(la, "liquidate", dm, used)
	chain.Emit("Liquidation",
		"borrower", borrower.String(),
		"liquidator", liquidator.String(),
		"debt", dm.Symbol, "repaid", strconv.FormatInt(used, 10),
		"collateral", cm.Symbol, "seized", strconv.FormatInt(seize, 10))
	return used
}

// solvency returns an error message when a's debt exceeds its borrow limit.
func solvency(a *Account) string {
	h := a.health(markets, strictPrice)
	if h.Debt > h.BorrowLimit {
		return ufmt.Sprintf("insufficient collateral: debt $%s > limit $%s",
			usd(h.Debt), usd(h.BorrowLimit))
	}
	return ""
}

func maxWithdraw(a *Account, m *Market, ms []*Market, price priceFn) int64 {
	bal := a.supplied(m)
	if bal == 0 {
		return 0
	}
	limit := bal
	h := a.health(ms, price)
	if h.Debt > 0 && m.CollateralFactorBps > 0 {
		free := h.BorrowLimit - h.Debt
		if free <= 0 {
			return 0
		}
		p := price(m)
		if p == 0 {
			return 0
		}
		v := lm.MulDiv(free, lm.BPS, m.CollateralFactorBps)
		amt := lm.AmountForValue(v, p, m.Decimals)
		if amt < limit {
			limit = amt
		}
	}
	if limit > m.Cash {
		limit = m.Cash
	}
	return limit
}

func maxBorrow(a *Account, m *Market, ms []*Market, price priceFn) int64 {
	if a == nil {
		return 0
	}
	h := a.health(ms, price)
	free := h.BorrowLimit - h.Debt
	if free <= 0 {
		return 0
	}
	p := price(m)
	if p == 0 {
		return 0
	}
	amt := lm.AmountForValue(free, p, m.Decimals)
	if amt > m.Cash {
		amt = m.Cash
	}
	if m.BorrowCap > 0 {
		room := m.BorrowCap - m.totalBorrows()
		if room < amt {
			amt = room
		}
	}
	if amt < 0 {
		return 0
	}
	return amt
}

func record(a *Account, kind string, m *Market, amount int64) {
	totalTxs++
	a.Txs++
	activity = append(activity, Activity{
		Time: time.Now().Unix(), Kind: kind, User: a.Addr, Symbol: m.Symbol, Amount: amount,
	})
	if len(activity) > activitySize {
		activity = activity[len(activity)-activitySize:]
	}
	chain.Emit(strings.ToUpper(kind[:1])+kind[1:],
		"user", a.Addr.String(), "asset", m.Symbol, "amount", strconv.FormatInt(amount, 10))
}

// ---------------------------------------------------------------------------
// Admin

// ListMarket lists a GRC20 registered in grc20reg. Admin only.
func ListMarket(cur realm, key string, cf, lt, bonus, rf, base, slope1, slope2, kink int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	listGRC20(key, cf, lt, bonus, rf, lm.RateModel{BaseBps: base, Slope1Bps: slope1, Slope2Bps: slope2, KinkBps: kink})
}

func listGRC20(key string, cf, lt, bonus, rf int64, model lm.RateModel) {
	tok := grc20reg.Get(key)
	if tok == nil {
		panic("token not found in grc20reg: " + key)
	}
	listMarket(key, tok.GetName(), tok.GetSymbol(), tok.GetDecimals(), false, cf, lt, bonus, rf, model)
}

func listMarket(key, name, symbol string, decimals int, native bool, cf, lt, bonus, rf int64, model lm.RateModel) {
	if marketByKey.Has(key) {
		panic("market already listed")
	}
	if decimals < 0 || decimals > 18 {
		panic("unsupported decimals")
	}
	validateRisk(cf, lt, bonus, rf)
	checkErr(model.Validate())
	m := &Market{
		ID: len(markets), Key: key, Name: name, Symbol: symbol, Decimals: decimals, Native: native,
		BorrowIndex: lm.IndexScale, LastAccrual: time.Now().Unix(),
		CollateralFactorBps: cf, LiqThresholdBps: lt, LiqBonusBps: bonus, ReserveFactorBps: rf,
		Model: model,
	}
	markets = append(markets, m)
	marketByKey.Set(key, m)
	chain.Emit("MarketListed", "key", key, "symbol", symbol)
}

func validateRisk(cf, lt, bonus, rf int64) {
	if cf < 0 || lt < cf || lt >= lm.BPS {
		panic("need 0 <= collateral factor <= liquidation threshold < 100%")
	}
	if bonus < 0 || bonus > 2_500 {
		panic("liquidation bonus must be within 0-25%")
	}
	// keep the bonus from making liquidations insolvent
	if lm.ApplyBps(lt, lm.BPS+bonus) >= lm.BPS {
		panic("liquidation threshold * (1 + bonus) must stay below 100%")
	}
	if rf < 0 || rf > 5_000 {
		panic("reserve factor must be within 0-50%")
	}
}

// SetRiskParams updates collateral factor, liquidation threshold, bonus and
// reserve factor (bps). Admin only.
func SetRiskParams(cur realm, key string, cf, lt, bonus, rf int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	validateRisk(cf, lt, bonus, rf)
	m := mustMarket(key)
	m.accrue()
	m.CollateralFactorBps, m.LiqThresholdBps, m.LiqBonusBps, m.ReserveFactorBps = cf, lt, bonus, rf
}

// SetRateModel updates the interest rate model. Admin only.
func SetRateModel(cur realm, key string, base, slope1, slope2, kink int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	model := lm.RateModel{BaseBps: base, Slope1Bps: slope1, Slope2Bps: slope2, KinkBps: kink}
	checkErr(model.Validate())
	m := mustMarket(key)
	m.accrue()
	m.Model = model
}

// SetCaps sets supply and borrow caps in base units (0 = unlimited). Admin only.
func SetCaps(cur realm, key string, supplyCap, borrowCap int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	m := mustMarket(key)
	m.SupplyCap, m.BorrowCap = supplyCap, borrowCap
}

// SetPaused stops new supply and borrow in a market (repay, withdraw and
// liquidations keep working). Admin only.
func SetPaused(cur realm, key string, paused bool) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	mustMarket(key).Paused = paused
}

// SetMaxPriceAge sets the oracle staleness limit in seconds. Admin only.
func SetMaxPriceAge(cur realm, seconds int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	if seconds < 60 {
		panic("too short")
	}
	MaxPriceAge = seconds
}

// WithdrawReserves sends protocol reserves to the given address. Admin only.
func WithdrawReserves(cur realm, key string, amount int64, to address) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	m := mustMarket(key)
	m.accrue()
	if amount <= 0 || amount > m.Reserves || amount > m.Cash {
		panic("invalid amount")
	}
	m.Reserves -= amount
	m.Cash -= amount
	push(cur, m, to, amount)
}

// ---------------------------------------------------------------------------
// Read API (use with vm/qeval)

// PoolAddress is the address to approve GRC20 spending for.
func PoolAddress() address { return chain.PackageAddress(PkgPath) }

func mustMarket(key string) *Market {
	v := marketByKey.Get(key)
	if v == nil {
		panic("unknown market: " + key)
	}
	return v.(*Market)
}

// MarketsJSON returns every market with live (accrued) figures.
func MarketsJSON() string {
	ms := snapshot()
	var b strings.Builder
	b.WriteString("[")
	for i, m := range ms {
		if i > 0 {
			b.WriteString(",")
		}
		p, at, _ := oracle.GetPrice(m.Key)
		u := m.utilization()
		b.WriteString(ufmt.Sprintf(
			`{"id":%d,"key":%s,"name":%s,"symbol":%s,"decimals":%d,"native":%t,`+
				`"price":%d,"priceUpdatedAt":%d,"cash":%d,"totalSupply":%d,"totalBorrows":%d,"reserves":%d,`+
				`"utilBps":%d,"borrowRateBps":%d,"supplyRateBps":%d,"collateralFactorBps":%d,"liqThresholdBps":%d,`+
				`"liqBonusBps":%d,"reserveFactorBps":%d,"supplyCap":%d,"borrowCap":%d,"paused":%t,`+
				`"model":{"base":%d,"slope1":%d,"slope2":%d,"kink":%d}}`,
			m.ID, strconv.Quote(m.Key), strconv.Quote(m.Name), strconv.Quote(m.Symbol), m.Decimals, m.Native,
			p, at, m.Cash, m.totalAssets(), m.totalBorrows(), m.Reserves,
			u, m.Model.BorrowRateBps(u), m.Model.SupplyRateBps(u, m.ReserveFactorBps),
			m.CollateralFactorBps, m.LiqThresholdBps, m.LiqBonusBps, m.ReserveFactorBps,
			m.SupplyCap, m.BorrowCap, m.Paused,
			m.Model.BaseBps, m.Model.Slope1Bps, m.Model.Slope2Bps, m.Model.KinkBps))
	}
	b.WriteString("]")
	return b.String()
}

// AccountJSON returns addr's positions and health. healthFactor is -1 when
// the account has no debt.
func AccountJSON(addr address) string {
	ms := snapshot()
	a := getAccount(addr)
	if a == nil {
		a = &Account{Addr: addr}
		a.grow()
	}
	h := a.health(ms, viewPrice)
	hf := h.Factor()
	if hf == math.MaxInt64 {
		hf = -1
	}
	var b strings.Builder
	b.WriteString(ufmt.Sprintf(`{"address":%s,"collateral":%d,"borrowLimit":%d,"liqThreshold":%d,"debt":%d,"healthFactor":%d,"txs":%d,"positions":[`,
		strconv.Quote(addr.String()), h.Collateral, h.BorrowLimit, h.LiqThreshold, h.Debt, hf, a.Txs))
	for i, m := range ms {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"key":%s,"symbol":%s,"supplied":%d,"borrowed":%d,"maxWithdraw":%d,"maxBorrow":%d}`,
			strconv.Quote(m.Key), strconv.Quote(m.Symbol), a.supplied(m), a.debt(m),
			maxWithdraw(a, m, ms, viewPrice), maxBorrow(a, m, ms, viewPrice)))
	}
	b.WriteString("]}")
	return b.String()
}

// StatsJSON returns protocol-wide totals in USD (1e8).
func StatsJSON() string {
	ms := snapshot()
	var supplied, borrowed int64
	for _, m := range ms {
		p := viewPrice(m)
		supplied += lm.ValueOf(m.totalAssets(), p, m.Decimals)
		borrowed += lm.ValueOf(m.totalBorrows(), p, m.Decimals)
	}
	return ufmt.Sprintf(`{"users":%d,"txs":%d,"supplied":%d,"borrowed":%d,"markets":%d,"maxPriceAge":%d}`,
		accounts.Size(), totalTxs, supplied, borrowed, len(ms), MaxPriceAge)
}

// ActivityJSON returns the most recent actions, newest first.
func ActivityJSON() string {
	var b strings.Builder
	b.WriteString("[")
	for i := len(activity) - 1; i >= 0; i-- {
		e := activity[i]
		if i != len(activity)-1 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"time":%d,"kind":%s,"user":%s,"symbol":%s,"amount":%d}`,
			e.Time, strconv.Quote(e.Kind), strconv.Quote(e.User.String()), strconv.Quote(e.Symbol), e.Amount))
	}
	b.WriteString("]")
	return b.String()
}

type riskRow struct {
	addr address
	h    Health
}

func atRisk(limit int) []riskRow {
	ms := snapshot()
	var rows []riskRow
	accounts.Iterate("", "", func(_ string, v any) bool {
		a := v.(*Account)
		a.grow()
		h := a.health(ms, viewPrice)
		if h.Debt > 0 {
			rows = append(rows, riskRow{a.Addr, h})
		}
		return false
	})
	// insertion sort: lowest health first (sort.Slice is not available in gno)
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].h.Factor() < rows[j-1].h.Factor(); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > limit {
		rows = rows[:limit]
	}
	return rows
}

// AtRiskJSON lists borrowers sorted by health factor, lowest first.
func AtRiskJSON(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 25
	}
	var b strings.Builder
	b.WriteString("[")
	for i, r := range atRisk(limit) {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"address":%s,"healthFactor":%d,"debt":%d,"collateral":%d}`,
			strconv.Quote(r.addr.String()), r.h.Factor(), r.h.Debt, r.h.Collateral))
	}
	b.WriteString("]")
	return b.String()
}

// ---------------------------------------------------------------------------
// gnoweb

func Render(path string) string {
	if strings.HasPrefix(path, "account/") {
		return renderAccount(address(strings.TrimPrefix(path, "account/")))
	}
	return renderHome()
}

func renderHome() string {
	ms := snapshot()
	var b strings.Builder
	b.WriteString("# Hearth\n\n")
	b.WriteString("**Lend and borrow on gno.land.** Supply GNOT or GRC20 tokens to earn interest, ")
	b.WriteString("or borrow against them. Rates follow utilization, prices come from the ")
	b.WriteString("[Hearth oracle](/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/oracle).\n\n")

	var supplied, borrowed int64
	for _, m := range ms {
		p := viewPrice(m)
		supplied += lm.ValueOf(m.totalAssets(), p, m.Decimals)
		borrowed += lm.ValueOf(m.totalBorrows(), p, m.Decimals)
	}
	b.WriteString(ufmt.Sprintf("| Total supplied | Total borrowed | Accounts | Transactions |\n|---:|---:|---:|---:|\n| $%s | $%s | %d | %d |\n\n",
		usd(supplied), usd(borrowed), accounts.Size(), totalTxs))

	b.WriteString("## Markets\n\n")
	b.WriteString("| Asset | Price | Supplied | Borrowed | APY (supply / borrow) |\n")
	b.WriteString("|---|---:|---:|---:|---:|\n")
	for _, m := range ms {
		u := m.utilization()
		b.WriteString(ufmt.Sprintf("| **%s** | $%s | %s | %s | %s / %s |\n",
			m.Symbol, fixed(viewPrice(m), 8, 4), amt(m.totalAssets(), m.Decimals), amt(m.totalBorrows(), m.Decimals),
			pct(m.Model.SupplyRateBps(u, m.ReserveFactorBps)), pct(m.Model.BorrowRateBps(u))))
	}
	b.WriteString("\n_Utilization: ")
	for i, m := range ms {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString(m.Symbol + " " + pct(m.utilization()))
	}
	b.WriteString(". Collateral factors: ")
	for i, m := range ms {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString(m.Symbol + " " + pct(m.CollateralFactorBps))
	}
	b.WriteString("._\n\n")

	rows := atRisk(5)
	if len(rows) > 0 {
		b.WriteString("\n## Watchtower\n\nLowest health factors right now:\n\n| Account | Health | Debt |\n|---|---:|---:|\n")
		for _, r := range rows {
			b.WriteString(ufmt.Sprintf("| [%s](/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/pool:account/%s) | %s | $%s |\n",
				short(r.addr.String()), r.addr.String(), hfStr(r.h.Factor()), usd(r.h.Debt)))
		}
	}

	if len(activity) > 0 {
		b.WriteString("\n## Recent activity\n\n")
		n := 0
		for i := len(activity) - 1; i >= 0 && n < 10; i-- {
			e := activity[i]
			mk := mustMarketBySymbol(e.Symbol)
			b.WriteString(ufmt.Sprintf("- %s **%s** %s %s _(%s)_\n",
				short(e.User.String()), e.Kind, amt(e.Amount, mk.Decimals), e.Symbol,
				time.Unix(e.Time, 0).UTC().Format("Jan 2 15:04 UTC")))
			n++
		}
	}

	b.WriteString("\n## Use it\n\n")
	b.WriteString("- Web app: see the project README.\n")
	b.WriteString("- Your position: `/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/pool:account/<your g1 address>`\n")
	b.WriteString("- Supply GNOT: call `SupplyNative` with `-send 1000000ugnot`.\n")
	b.WriteString("- Supply a token: `Approve` the pool address `" + PoolAddress().String() + "` on the token, then call `Supply`.\n")
	return b.String()
}

func renderAccount(addr address) string {
	ms := snapshot()
	a := getAccount(addr)
	var b strings.Builder
	b.WriteString("# Hearth account\n\n`" + addr.String() + "`\n\n")
	if a == nil {
		b.WriteString("No positions yet.\n")
		return b.String()
	}
	h := a.health(ms, viewPrice)
	b.WriteString(ufmt.Sprintf("| Collateral | Borrow limit | Debt | Health factor |\n|---:|---:|---:|---:|\n| $%s | $%s | $%s | %s |\n\n",
		usd(h.Collateral), usd(h.BorrowLimit), usd(h.Debt), hfStr(h.Factor())))
	b.WriteString("| Asset | Supplied | Borrowed |\n|---|---:|---:|\n")
	for _, m := range ms {
		s, d := a.supplied(m), a.debt(m)
		if s == 0 && d == 0 {
			continue
		}
		b.WriteString(ufmt.Sprintf("| %s | %s | %s |\n", m.Symbol, amt(s, m.Decimals), amt(d, m.Decimals)))
	}
	return b.String()
}

func mustMarketBySymbol(sym string) *Market {
	for _, m := range markets {
		if m.Symbol == sym {
			return m
		}
	}
	return markets[0]
}

// ---------------------------------------------------------------------------
// formatting helpers

func usd(v int64) string { return fixed(v, 8, 2) }

func amt(v int64, decimals int) string {
	shown := 2
	if decimals < shown {
		shown = decimals
	}
	return fixed(v, decimals, shown)
}

func fixed(v int64, decimals, shown int) string {
	neg := v < 0
	if neg {
		v = -v
	}
	scale := lm.Pow10(decimals)
	whole := v / scale
	frac := v % scale
	s := commas(whole)
	if shown > 0 {
		fs := strconv.FormatInt(frac+scale, 10)[1:]
		s += "." + fs[:shown]
	}
	if neg {
		s = "-" + s
	}
	return s
}

func commas(n int64) string {
	s := strconv.FormatInt(n, 10)
	if len(s) <= 3 {
		return s
	}
	var out []byte
	pre := len(s) % 3
	if pre > 0 {
		out = append(out, s[:pre]...)
	}
	for i := pre; i < len(s); i += 3 {
		if len(out) > 0 {
			out = append(out, ',')
		}
		out = append(out, s[i:i+3]...)
	}
	return string(out)
}

func pct(bps int64) string { return fixed(bps, 2, 2) + "%" }

func hfStr(hf int64) string {
	if hf == math.MaxInt64 {
		return "∞"
	}
	return fixed(hf, 4, 2)
}

func short(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}
