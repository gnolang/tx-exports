// Package perp is Hearth's perpetual futures engine.
//
// Traders open leveraged long or short positions on oracle-priced markets
// (BTC, ETH, SOL, GNOT, HLUM) with isolated HUSD margin. A shared liquidity
// vault is the counterparty to every trade: it earns trading fees and trader
// losses and pays trader profits. Liquidity providers deposit HUSD into the
// vault for shares.
//
// Mechanics:
//
//   - Entry and exit happen at the oracle price plus or minus a small spread.
//   - Opening and closing each pay a fee (bps of size) to the vault.
//   - Funding follows open-interest skew: when longs outweigh shorts, longs pay
//     shorts (and the vault covers the imbalance), and vice versa.
//   - A position whose equity falls under the maintenance margin can be
//     liquidated by anyone, who earns a liquidation fee.
//   - Positions can carry take-profit and stop-loss prices; anyone may execute
//     a triggered order and earn a small keeper fee from the position.
//
// All amounts are in HUSD base units (6 decimals), prices use 8 decimals.
package perp

import (
	"chain"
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
	PkgPath       = "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/perp"
	CollateralKey = "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/husd.HUSD"

	USD          = int64(1_000_000) // 1 HUSD
	BPS          = int64(10_000)
	FundingScale = int64(1_000_000_000_000) // funding index per 1 unit of size
	MinSize      = 10 * USD
	MinMargin    = 1 * USD
	KeeperFee    = USD / 2 // paid to whoever executes a TP/SL
	LiqFeeBps    = int64(50)
	// The vault keeps this share of the larger side's open interest locked.
	ReserveBps = int64(1_000)

	tradesSize = 120
)

var (
	Admin = ownable.NewWithAddress("g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf")

	// MaxPriceAge is the oldest oracle price (seconds) the engine will trade on.
	MaxPriceAge = int64(15 * 60)

	markets     []*Market
	marketBySym = avl.NewTree() // symbol -> *Market

	positions = avl.NewTree() // padded id -> *Position
	byOwner   = avl.NewTree() // owner -> *avl.Tree(padded id -> true)
	nextID    = int64(0)

	vault    Vault
	lpShares = avl.NewTree() // owner -> int64 shares

	traders = avl.NewTree() // owner -> *Trader
	trades  []Trade

	totalMargin int64 // margin held for open positions
)

type Market struct {
	ID        int
	Symbol    string // BTC
	OracleKey string
	Name      string

	MaxLeverage      int64 // x, e.g. 25
	MaintenanceBps   int64
	FeeBps           int64 // per side
	SpreadBps        int64
	OICap            int64 // max size per side, HUSD
	MaxFundingBpsDay int64 // funding per day at 100% skew

	LongSize, ShortSize int64 // open interest in HUSD
	LongQty, ShortQty   int64 // open interest in asset units (6 decimals)
	FundingIndex        int64 // cumulative, signed, FundingScale per 1 size unit
	LastFunding         int64

	Volume int64
	Trades int64
	Paused bool
}

type Position struct {
	ID         int64
	Owner      address
	Market     int
	Long       bool
	Size       int64 // notional at entry, HUSD
	Qty        int64 // asset units, 6 decimals
	Margin     int64 // HUSD
	EntryPrice int64
	Funding    int64 // market funding index at open
	OpenedAt   int64
	TakeProfit int64 // price, 0 = none
	StopLoss   int64 // price, 0 = none
}

type Vault struct {
	Cash        int64 // HUSD owned by LPs (incl. fees and realized trader PnL)
	TotalShares int64
	FeesEarned  int64
}

type Trader struct {
	Addr        address
	RealizedPnL int64
	Volume      int64
	Trades      int64
	Liquidated  int64
}

type Trade struct {
	Time   int64
	Market string
	Kind   string // open, close, liquidate, tp, sl
	Long   bool
	Size   int64
	Price  int64
	Trader address
	PnL    int64
}

func init(cur realm) {
	addMarket("BTC", "BTC", "Bitcoin", 25, 100, 6, 2, 200_000*USD, 60)
	addMarket("ETH", "ETH", "Ether", 25, 100, 6, 2, 200_000*USD, 60)
	addMarket("SOL", "SOL", "Solana", 20, 125, 8, 3, 100_000*USD, 80)
	addMarket("GNOT", "ugnot", "GNOT", 10, 250, 10, 5, 50_000*USD, 100)
	addMarket("HLUM", "gno.land/r/g1rjw4nel8mu4x90nxe5prl78x04q64vs2ukfmmf/hearth/hlum.HLUM", "Hearth Lumen", 10, 250, 10, 8, 50_000*USD, 100)
}

// ---------------------------------------------------------------------------
// math helpers

// smul returns a*b/c for signed a, b and positive c, truncated toward zero.
func smul(a, b, c int64) int64 {
	neg := false
	if a < 0 {
		a, neg = -a, !neg
	}
	if b < 0 {
		b, neg = -b, !neg
	}
	r := lm.MulDiv(a, b, c)
	if neg {
		return -r
	}
	return r
}

func abs(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}

func pad(id int64) string { return ufmt.Sprintf("%012d", id) }

// ---------------------------------------------------------------------------
// prices & funding

func markPrice(m *Market) int64 { return oracle.MustGetFresh(m.OracleKey, MaxPriceAge) }

func viewPrice(m *Market) int64 {
	p, _, _ := oracle.GetPrice(m.OracleKey)
	return p
}

// execPrice applies the spread against the trader.
func execPrice(m *Market, p int64, buying bool) int64 {
	if buying {
		return p + lm.MulDivUp(p, m.SpreadBps, BPS)
	}
	return p - lm.MulDiv(p, m.SpreadBps, BPS)
}

// skewBps is (longs - shorts) / (longs + shorts) in bps.
func (m *Market) skewBps() int64 {
	tot := m.LongSize + m.ShortSize
	if tot == 0 {
		return 0
	}
	return smul(m.LongSize-m.ShortSize, BPS, tot)
}

// FundingRateBpsDay is the current daily rate paid by longs (negative: paid by shorts).
func (m *Market) fundingRateBpsDay() int64 { return smul(m.skewBps(), m.MaxFundingBpsDay, BPS) }

func (m *Market) fundingIndexAt(now int64) int64 {
	dt := now - m.LastFunding
	if dt <= 0 {
		return m.FundingIndex
	}
	skew := m.skewBps()
	if skew == 0 {
		return m.FundingIndex
	}
	mag := lm.MulDiv(abs(skew)*m.MaxFundingBpsDay*dt, FundingScale, BPS*BPS*86_400)
	if skew < 0 {
		mag = -mag
	}
	return m.FundingIndex + mag
}

func (m *Market) settleFunding() {
	now := time.Now().Unix()
	m.FundingIndex = m.fundingIndexAt(now)
	m.LastFunding = now
}

// ---------------------------------------------------------------------------
// position math

func (p *Position) value(price int64) int64 { return lm.MulDiv(p.Qty, price, lm.PriceScale) }

func (p *Position) pnl(price int64) int64 {
	if p.Long {
		return p.value(price) - p.Size
	}
	return p.Size - p.value(price)
}

// fundingOwed is positive when the position owes funding.
func (p *Position) fundingOwed(idx int64) int64 {
	owed := smul(p.Size, idx-p.Funding, FundingScale)
	if p.Long {
		return owed
	}
	return -owed
}

func (p *Position) equity(m *Market, price, idx int64) int64 {
	return p.Margin + p.pnl(price) - p.fundingOwed(idx)
}

func (p *Position) liquidatable(m *Market, price, idx int64) bool {
	return p.equity(m, price, idx) <= lm.MulDiv(p.Size, m.MaintenanceBps, BPS)
}

// liqPrice is the oracle price at which the position becomes liquidatable,
// holding funding constant.
func (p *Position) liqPrice(m *Market, idx int64) int64 {
	if p.Qty == 0 {
		return 0
	}
	mm := lm.MulDiv(p.Size, m.MaintenanceBps, BPS)
	f := p.fundingOwed(idx)
	var num int64
	if p.Long {
		num = p.Size + mm - p.Margin + f
	} else {
		num = p.Margin + p.Size - f - mm
	}
	if num <= 0 {
		return 0
	}
	return lm.MulDiv(num, lm.PriceScale, p.Qty)
}

func (m *Market) addOI(p *Position, sign int64) {
	if p.Long {
		m.LongSize += sign * p.Size
		m.LongQty += sign * p.Qty
	} else {
		m.ShortSize += sign * p.Size
		m.ShortQty += sign * p.Qty
	}
	if m.LongSize < 0 {
		m.LongSize = 0
	}
	if m.ShortSize < 0 {
		m.ShortSize = 0
	}
	if m.LongQty < 0 {
		m.LongQty = 0
	}
	if m.ShortQty < 0 {
		m.ShortQty = 0
	}
}

// traderPnL is the aggregate unrealized PnL of all traders in m at price.
func (m *Market) traderPnL(price int64) int64 {
	longs := lm.MulDiv(m.LongQty, price, lm.PriceScale) - m.LongSize
	shorts := m.ShortSize - lm.MulDiv(m.ShortQty, price, lm.PriceScale)
	return longs + shorts
}

// ---------------------------------------------------------------------------
// vault

// NAV is vault cash minus what the vault owes traders right now.
func NAV() int64 {
	nav := vault.Cash
	for _, m := range markets {
		if p := viewPrice(m); p > 0 {
			nav -= m.traderPnL(p)
		}
	}
	if nav < 0 {
		return 0
	}
	return nav
}

func reserved() int64 {
	var r int64
	for _, m := range markets {
		side := m.LongSize
		if m.ShortSize > side {
			side = m.ShortSize
		}
		r += lm.MulDiv(side, ReserveBps, BPS)
	}
	return r
}

// DepositLiquidity adds HUSD to the vault for shares. Needs an allowance.
func DepositLiquidity(cur realm, amount int64) {
	if amount < USD {
		panic("minimum deposit is 1 HUSD")
	}
	caller := cur.Previous().Address()
	nav := NAV()
	shares := lm.MulDiv(amount, vault.TotalShares+USD, nav+USD)
	if shares <= 0 {
		panic("amount too small")
	}
	pull(cur, caller, amount)
	vault.Cash += amount
	vault.TotalShares += shares
	lpShares.Set(caller.String(), sharesOf(caller)+shares)
	chain.Emit("VaultDeposit", "lp", caller.String(), "amount", itoa(amount), "shares", itoa(shares))
}

// WithdrawLiquidity burns shares (0 = all) for HUSD at current NAV.
func WithdrawLiquidity(cur realm, shares int64) {
	caller := cur.Previous().Address()
	have := sharesOf(caller)
	if shares <= 0 || shares > have {
		shares = have
	}
	if shares == 0 {
		panic("no vault shares")
	}
	amount := lm.MulDiv(shares, NAV()+USD, vault.TotalShares+USD)
	if amount > vault.Cash {
		amount = vault.Cash // rounding from the virtual offset on a full exit
	}
	if amount > vault.Cash-reserved() {
		panic("vault liquidity is reserved for open positions; try a smaller amount")
	}
	vault.Cash -= amount
	vault.TotalShares -= shares
	lpShares.Set(caller.String(), have-shares)
	push(cur, caller, amount)
	chain.Emit("VaultWithdraw", "lp", caller.String(), "amount", itoa(amount), "shares", itoa(shares))
}

func sharesOf(addr address) int64 {
	if v := lpShares.Get(addr.String()); v != nil {
		return v.(int64)
	}
	return 0
}

// ---------------------------------------------------------------------------
// token movement

func pull(cur realm, from address, amount int64) {
	tok := grc20reg.MustGet(CollateralKey)
	checkErr(tok.RealmTeller(0, cur).TransferFrom(0, cur, from, cur.Address(), amount))
}

func push(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	tok := grc20reg.MustGet(CollateralKey)
	checkErr(tok.RealmTeller(0, cur).Transfer(0, cur, to, amount))
}

// ---------------------------------------------------------------------------
// trading

// OpenPosition opens a position of size HUSD notional backed by margin HUSD
// (the opening fee is taken from margin). takeProfit / stopLoss are optional
// prices (0 = none). Needs an HUSD allowance of margin for the perp realm.
func OpenPosition(cur realm, symbol string, long bool, margin, size, takeProfit, stopLoss int64) int64 {
	m := mustMarket(symbol)
	if m.Paused {
		panic("market paused")
	}
	if size < MinSize {
		panic("minimum size is 10 HUSD")
	}
	caller := cur.Previous().Address()
	fee := lm.MulDivUp(size, m.FeeBps, BPS)
	if margin-fee < MinMargin {
		panic("margin too small after fees")
	}
	net := margin - fee
	if size > net*m.MaxLeverage {
		panic(ufmt.Sprintf("leverage above %dx", m.MaxLeverage))
	}
	if long && m.LongSize+size > m.OICap || !long && m.ShortSize+size > m.OICap {
		panic("open interest cap reached")
	}
	m.settleFunding()
	price := markPrice(m)
	entry := execPrice(m, price, long)

	// the vault must be able to carry the new skew
	newSkew := m.LongSize - m.ShortSize
	if long {
		newSkew += size
	} else {
		newSkew -= size
	}
	if abs(newSkew) > NAV() {
		panic("not enough vault liquidity for this size")
	}

	pull(cur, caller, margin)
	nextID++
	p := &Position{
		ID: nextID, Owner: caller, Market: m.ID, Long: long,
		Size: size, Qty: lm.MulDiv(size, lm.PriceScale, entry), Margin: net,
		EntryPrice: entry, Funding: m.FundingIndex, OpenedAt: time.Now().Unix(),
	}
	setTriggers(p, takeProfit, stopLoss)
	if p.liquidatable(m, price, m.FundingIndex) {
		panic("position would open liquidatable")
	}
	positions.Set(pad(p.ID), p)
	ownerIndex(caller).Set(pad(p.ID), true)
	m.addOI(p, 1)
	totalMargin += net
	vault.Cash += fee
	vault.FeesEarned += fee
	m.Volume += size
	m.Trades++
	t := trader(caller)
	t.Volume += size
	t.Trades++
	recordTrade(m, "open", p.Long, size, entry, caller, 0)
	chain.Emit("PositionOpened", "id", itoa(p.ID), "trader", caller.String(), "market", m.Symbol,
		"side", side(long), "size", itoa(size), "price", itoa(entry))
	return p.ID
}

// ClosePosition closes sizeDelta of a position (<= 0 or >= size closes it all).
func ClosePosition(cur realm, id int64, sizeDelta int64) {
	p := mustPosition(id)
	caller := cur.Previous().Address()
	if p.Owner != caller {
		panic("not your position")
	}
	m := markets[p.Market]
	m.settleFunding()
	price := markPrice(m)
	settle(cur, p, m, sizeDelta, execPrice(m, price, !p.Long), "close", address(""))
}

// AddMargin adds HUSD margin to your position. Needs an allowance.
func AddMargin(cur realm, id int64, amount int64) {
	if amount <= 0 {
		panic("amount must be positive")
	}
	p := mustPosition(id)
	caller := cur.Previous().Address()
	if p.Owner != caller {
		panic("not your position")
	}
	pull(cur, caller, amount)
	p.Margin += amount
	totalMargin += amount
	chain.Emit("MarginAdded", "id", itoa(id), "amount", itoa(amount))
}

// SetTriggers sets take-profit and stop-loss prices (0 clears).
func SetTriggers(cur realm, id int64, takeProfit, stopLoss int64) {
	p := mustPosition(id)
	if p.Owner != cur.Previous().Address() {
		panic("not your position")
	}
	setTriggers(p, takeProfit, stopLoss)
}

func setTriggers(p *Position, tp, sl int64) {
	if tp < 0 || sl < 0 {
		panic("trigger prices must be positive")
	}
	if p.Long && tp > 0 && sl > 0 && tp <= sl || !p.Long && tp > 0 && sl > 0 && tp >= sl {
		panic("take-profit and stop-loss are on the wrong sides")
	}
	p.TakeProfit, p.StopLoss = tp, sl
}

// Liquidate closes an under-margined position. The caller earns a fee.
func Liquidate(cur realm, id int64) {
	p := mustPosition(id)
	m := markets[p.Market]
	m.settleFunding()
	price := markPrice(m)
	if !p.liquidatable(m, price, m.FundingIndex) {
		panic("position is healthy")
	}
	settle(cur, p, m, 0, price, "liquidate", cur.Previous().Address())
}

// ExecuteTrigger fills a triggered take-profit or stop-loss. The caller earns
// KeeperFee from the position's payout.
func ExecuteTrigger(cur realm, id int64) {
	p := mustPosition(id)
	m := markets[p.Market]
	m.settleFunding()
	price := markPrice(m)
	kind := triggered(p, price)
	if kind == "" {
		panic("no trigger hit")
	}
	settle(cur, p, m, 0, execPrice(m, price, !p.Long), kind, cur.Previous().Address())
}

func triggered(p *Position, price int64) string {
	if p.Long {
		if p.TakeProfit > 0 && price >= p.TakeProfit {
			return "tp"
		}
		if p.StopLoss > 0 && price <= p.StopLoss {
			return "sl"
		}
	} else {
		if p.TakeProfit > 0 && price <= p.TakeProfit {
			return "tp"
		}
		if p.StopLoss > 0 && price >= p.StopLoss {
			return "sl"
		}
	}
	return ""
}

// settle realizes (part of) a position at exit price. keeper receives the
// liquidation or trigger fee when set.
func settle(cur realm, p *Position, m *Market, sizeDelta, exit int64, kind string, keeper address) {
	full := sizeDelta <= 0 || sizeDelta >= p.Size || kind != "close"
	part := &Position{}
	*part = *p
	if !full {
		part.Size = sizeDelta
		part.Qty = lm.MulDiv(p.Qty, sizeDelta, p.Size)
		part.Margin = lm.MulDiv(p.Margin, sizeDelta, p.Size)
		if part.Size < MinSize/2 {
			panic("partial close too small")
		}
	}

	pnl := part.pnl(exit)
	funding := part.fundingOwed(m.FundingIndex)
	fee := lm.MulDivUp(part.Size, m.FeeBps, BPS)
	equity := part.Margin + pnl - funding

	var payout, keeperCut int64
	if kind == "liquidate" {
		keeperCut = lm.MulDiv(part.Size, LiqFeeBps, BPS)
		if equity < keeperCut {
			keeperCut = equity
		}
		if keeperCut < 0 {
			keeperCut = 0
		}
		payout = 0
		fee = 0
	} else {
		payout = equity - fee
		if payout < 0 {
			fee += payout // fee only as large as what is left
			if fee < 0 {
				fee = 0
			}
			payout = 0
		}
		if keeper != "" {
			keeperCut = KeeperFee
			if keeperCut > payout {
				keeperCut = payout
			}
			payout -= keeperCut
		}
	}

	// The vault absorbs everything that does not leave as payout.
	vault.Cash += part.Margin - payout - keeperCut
	vault.FeesEarned += fee
	if vault.Cash < 0 {
		// vault cannot cover the full profit: pay what it has
		payout += vault.Cash
		vault.Cash = 0
	}
	totalMargin -= part.Margin

	m.addOI(part, -1)
	m.Volume += part.Size
	m.Trades++
	t := trader(p.Owner)
	t.Volume += part.Size
	t.Trades++
	t.RealizedPnL += pnl - funding - fee
	if kind == "liquidate" {
		t.Liquidated++
	}

	if full {
		positions.Remove(pad(p.ID))
		ownerIndex(p.Owner).Remove(pad(p.ID))
	} else {
		p.Size -= part.Size
		p.Qty -= part.Qty
		p.Margin -= part.Margin
	}

	push(cur, p.Owner, payout)
	if keeper != "" {
		push(cur, keeper, keeperCut)
	}
	recordTrade(m, kind, p.Long, part.Size, exit, p.Owner, pnl-funding-fee)
	chain.Emit("PositionClosed", "id", itoa(p.ID), "trader", p.Owner.String(), "market", m.Symbol,
		"kind", kind, "size", itoa(part.Size), "price", itoa(exit), "pnl", itoa(pnl-funding-fee),
		"payout", itoa(payout))
}

// ---------------------------------------------------------------------------
// bookkeeping

func ownerIndex(addr address) *avl.Tree {
	if v := byOwner.Get(addr.String()); v != nil {
		return v.(*avl.Tree)
	}
	t := avl.NewTree()
	byOwner.Set(addr.String(), t)
	return t
}

func trader(addr address) *Trader {
	if v := traders.Get(addr.String()); v != nil {
		return v.(*Trader)
	}
	t := &Trader{Addr: addr}
	traders.Set(addr.String(), t)
	return t
}

func recordTrade(m *Market, kind string, long bool, size, price int64, who address, pnl int64) {
	trades = append(trades, Trade{
		Time: time.Now().Unix(), Market: m.Symbol, Kind: kind, Long: long,
		Size: size, Price: price, Trader: who, PnL: pnl,
	})
	if len(trades) > tradesSize {
		trades = trades[len(trades)-tradesSize:]
	}
}

func mustMarket(sym string) *Market {
	v := marketBySym.Get(sym)
	if v == nil {
		panic("unknown market: " + sym)
	}
	return v.(*Market)
}

func mustPosition(id int64) *Position {
	v := positions.Get(pad(id))
	if v == nil {
		panic("unknown position " + itoa(id))
	}
	return v.(*Position)
}

func side(long bool) string {
	if long {
		return "long"
	}
	return "short"
}

func itoa(v int64) string { return strconv.FormatInt(v, 10) }

func checkErr(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// ---------------------------------------------------------------------------
// admin

func addMarket(sym, key, name string, maxLev, mmBps, feeBps, spreadBps, oiCap, fundingBpsDay int64) {
	if marketBySym.Has(sym) {
		panic("market exists")
	}
	validateParams(maxLev, mmBps, feeBps, spreadBps)
	m := &Market{
		ID: len(markets), Symbol: sym, OracleKey: key, Name: name,
		MaxLeverage: maxLev, MaintenanceBps: mmBps, FeeBps: feeBps, SpreadBps: spreadBps,
		OICap: oiCap, MaxFundingBpsDay: fundingBpsDay, LastFunding: time.Now().Unix(),
	}
	markets = append(markets, m)
	marketBySym.Set(sym, m)
}

func validateParams(maxLev, mmBps, feeBps, spreadBps int64) {
	if maxLev < 1 || maxLev > 50 {
		panic("max leverage must be 1-50x")
	}
	// maintenance margin must sit below initial margin
	if mmBps <= 0 || mmBps*maxLev >= BPS {
		panic("maintenance margin must be below 1/maxLeverage")
	}
	if feeBps < 0 || feeBps > 100 || spreadBps < 0 || spreadBps > 100 {
		panic("fee and spread must be within 0-1%")
	}
}

// AddMarket lists a new perp market priced by oracle key. Admin only.
func AddMarket(cur realm, sym, key, name string, maxLev, mmBps, feeBps, spreadBps, oiCap, fundingBpsDay int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	addMarket(sym, key, name, maxLev, mmBps, feeBps, spreadBps, oiCap, fundingBpsDay)
}

// SetMarketParams updates risk parameters of a market. Admin only.
func SetMarketParams(cur realm, sym string, maxLev, mmBps, feeBps, spreadBps, oiCap, fundingBpsDay int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	validateParams(maxLev, mmBps, feeBps, spreadBps)
	m := mustMarket(sym)
	m.settleFunding()
	m.MaxLeverage, m.MaintenanceBps, m.FeeBps, m.SpreadBps = maxLev, mmBps, feeBps, spreadBps
	m.OICap, m.MaxFundingBpsDay = oiCap, fundingBpsDay
}

// SetPaused stops new positions in a market. Closing keeps working. Admin only.
func SetPaused(cur realm, sym string, paused bool) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	mustMarket(sym).Paused = paused
}

// SetMaxPriceAge sets the oracle staleness limit in seconds. Admin only.
func SetMaxPriceAge(cur realm, seconds int64) {
	Admin.AssertOwnedBy(cur.Previous().Address())
	if seconds < 30 {
		panic("too short")
	}
	MaxPriceAge = seconds
}

// ---------------------------------------------------------------------------
// read API

func PerpAddress() address { return chain.PackageAddress(PkgPath) }

// MarketsJSON returns all markets with live mark price, OI and funding.
func MarketsJSON() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("[")
	for i, m := range markets {
		if i > 0 {
			b.WriteString(",")
		}
		p, at, _ := oracle.GetPrice(m.OracleKey)
		b.WriteString(ufmt.Sprintf(
			`{"symbol":%s,"name":%s,"oracleKey":%s,"price":%d,"priceAt":%d,"maxLeverage":%d,"maintenanceBps":%d,`+
				`"feeBps":%d,"spreadBps":%d,"oiCap":%d,"longSize":%d,"shortSize":%d,"fundingBpsDay":%d,`+
				`"fundingIndex":%d,"volume":%d,"trades":%d,"paused":%t}`,
			strconv.Quote(m.Symbol), strconv.Quote(m.Name), strconv.Quote(m.OracleKey), p, at,
			m.MaxLeverage, m.MaintenanceBps, m.FeeBps, m.SpreadBps, m.OICap, m.LongSize, m.ShortSize,
			m.fundingRateBpsDay(), m.fundingIndexAt(now), m.Volume, m.Trades, m.Paused))
	}
	b.WriteString("]")
	return b.String()
}

func positionJSON(p *Position, now int64) string {
	m := markets[p.Market]
	idx := m.fundingIndexAt(now)
	price := viewPrice(m)
	pnl, eq, liq := int64(0), int64(0), false
	if price > 0 {
		pnl = p.pnl(price)
		eq = p.equity(m, price, idx)
		liq = p.liquidatable(m, price, idx)
	}
	return ufmt.Sprintf(
		`{"id":%d,"owner":%s,"market":%s,"long":%t,"size":%d,"qty":%d,"margin":%d,"entryPrice":%d,`+
			`"markPrice":%d,"pnl":%d,"funding":%d,"equity":%d,"liqPrice":%d,"liquidatable":%t,`+
			`"takeProfit":%d,"stopLoss":%d,"trigger":%s,"openedAt":%d}`,
		p.ID, strconv.Quote(p.Owner.String()), strconv.Quote(m.Symbol), p.Long, p.Size, p.Qty, p.Margin,
		p.EntryPrice, price, pnl, p.fundingOwed(idx), eq, p.liqPrice(m, idx), liq,
		p.TakeProfit, p.StopLoss, strconv.Quote(triggered(p, price)), p.OpenedAt)
}

// PositionsJSON returns an owner's open positions.
func PositionsJSON(owner address) string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("[")
	i := 0
	ownerIndex(owner).Iterate("", "", func(k string, _ any) bool {
		if v := positions.Get(k); v != nil {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(positionJSON(v.(*Position), now))
			i++
		}
		return false
	})
	b.WriteString("]")
	return b.String()
}

// OpenPositionsJSON returns open positions from offset (for keepers and UIs).
func OpenPositionsJSON(offset, limit int) string {
	if limit <= 0 || limit > 200 {
		limit = 200
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("[")
	i := 0
	positions.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(positionJSON(v.(*Position), now))
		i++
		return false
	})
	b.WriteString("]")
	return b.String()
}

// TradesJSON returns recent fills, newest first.
func TradesJSON(limit int) string {
	if limit <= 0 || limit > tradesSize {
		limit = tradesSize
	}
	var b strings.Builder
	b.WriteString("[")
	n := 0
	for i := len(trades) - 1; i >= 0 && n < limit; i-- {
		t := trades[i]
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"time":%d,"market":%s,"kind":%s,"long":%t,"size":%d,"price":%d,"trader":%s,"pnl":%d}`,
			t.Time, strconv.Quote(t.Market), strconv.Quote(t.Kind), t.Long, t.Size, t.Price,
			strconv.Quote(t.Trader.String()), t.PnL))
		n++
	}
	b.WriteString("]")
	return b.String()
}

// VaultJSON returns vault state, optionally with an LP's share.
func VaultJSON(lp address) string {
	nav := NAV()
	shares := sharesOf(lp)
	var value int64
	if vault.TotalShares > 0 {
		value = lm.MulDiv(shares, nav+USD, vault.TotalShares+USD)
	}
	var pnl int64
	for _, m := range markets {
		if p := viewPrice(m); p > 0 {
			pnl += m.traderPnL(p)
		}
	}
	return ufmt.Sprintf(`{"cash":%d,"nav":%d,"totalShares":%d,"feesEarned":%d,"reserved":%d,"traderPnl":%d,"totalMargin":%d,"openPositions":%d,"lpShares":%d,"lpValue":%d,"traders":%d}`,
		vault.Cash, nav, vault.TotalShares, vault.FeesEarned, reserved(), pnl, totalMargin, positions.Size(),
		shares, value, traders.Size())
}

// LeaderboardJSON returns traders sorted by realized PnL.
func LeaderboardJSON(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	var rows []*Trader
	traders.Iterate("", "", func(_ string, v any) bool {
		rows = append(rows, v.(*Trader))
		return false
	})
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].RealizedPnL > rows[j-1].RealizedPnL; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > limit {
		rows = rows[:limit]
	}
	var b strings.Builder
	b.WriteString("[")
	for i, t := range rows {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(ufmt.Sprintf(`{"trader":%s,"pnl":%d,"volume":%d,"trades":%d,"liquidated":%d}`,
			strconv.Quote(t.Addr.String()), t.RealizedPnL, t.Volume, t.Trades, t.Liquidated))
	}
	b.WriteString("]")
	return b.String()
}

// ---------------------------------------------------------------------------
// gnoweb

func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Hearth Perps\n\n")
	b.WriteString("Leveraged longs and shorts on oracle prices, with isolated HUSD margin. A shared vault takes the other side of every trade.\n\n")
	nav := NAV()
	b.WriteString(ufmt.Sprintf("| Vault NAV | Fees earned | Open positions | Traders |\n|---:|---:|---:|---:|\n| $%s | $%s | %d | %d |\n\n",
		money(nav), money(vault.FeesEarned), positions.Size(), traders.Size()))
	b.WriteString("## Markets\n\n| Market | Mark | Open interest (L / S) | Funding / day | Max lev. |\n|---|---:|---:|---:|---:|\n")
	for _, m := range markets {
		b.WriteString(ufmt.Sprintf("| **%s-PERP** | $%s | $%s / $%s | %s%% | %dx |\n",
			m.Symbol, priceStr(viewPrice(m)), money(m.LongSize), money(m.ShortSize),
			bpsStr(m.fundingRateBpsDay()), m.MaxLeverage))
	}
	if len(trades) > 0 {
		b.WriteString("\n## Latest fills\n\n")
		n := 0
		for i := len(trades) - 1; i >= 0 && n < 12; i-- {
			t := trades[i]
			b.WriteString(ufmt.Sprintf("- %s **%s %s-PERP** $%s @ $%s (%s)\n",
				short(t.Trader.String()), t.Kind+" "+side(t.Long), t.Market, money(t.Size), priceStr(t.Price),
				time.Unix(t.Time, 0).UTC().Format("15:04 UTC")))
			n++
		}
	}
	return b.String()
}

func money(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	s := strconv.FormatInt(v/USD, 10) + "." + strconv.FormatInt(v%USD+USD, 10)[1:3]
	if neg {
		return "-" + s
	}
	return s
}

func priceStr(p int64) string {
	s := strconv.FormatInt(p/lm.PriceScale, 10)
	frac := strconv.FormatInt(p%lm.PriceScale+lm.PriceScale, 10)[1:]
	if p < 100*lm.PriceScale {
		return s + "." + frac[:4]
	}
	return s + "." + frac[:2]
}

func bpsStr(bps int64) string {
	neg := bps < 0
	if neg {
		bps = -bps
	}
	s := strconv.FormatInt(bps/100, 10) + "." + strconv.FormatInt(bps%100+100, 10)[1:]
	if neg {
		return "-" + s
	}
	return s
}

func short(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
