// Package dex implements Kestrel, a fully on-chain Central Limit Order Book (CLOB)
// exchange on Gno.land with composable typed Go Hook Realms, zero-dust escrow vaults,
// single-tx on-chain grid market making, TWAP oracle reads, and native gnoweb SVG rendering.
package dex

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/hook"
	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/orderbook"
	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tokens"
	"gno.land/r/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/volhook"
)

type Market struct {
	ID           string
	BaseAsset    string
	QuoteAsset   string
	MakerFeeBps  int64
	TakerFeeBps  int64
	Creator      address
	Book         *orderbook.Book
	Hook         hook.MarketHook
	Active       bool
}

var (
	admin        address
	bootstrapped bool
	markets      *avl.Tree // marketID -> *Market
)

func init() {
	initVault()
	markets = avl.NewTree()
}

// Bootstrap initializes the admin, registers canonical testnet GRC20 assets (kUSD, kBTC),
// and creates the flagship GNOT-kUSD and kBTC-kUSD markets with VolGuard Hook attached.
// Callable once immediately after deployment.
func Bootstrap(cur realm) {
	if bootstrapped {
		panic("dex: already bootstrapped")
	}
	bootstrapped = true
	admin = cur.Previous().Address()

	// Register canonical testnet GRC20 assets bound to dex's realm capability
	registeredTokens.Set("kUSD", tokens.KUSDToken().RealmTeller(0, cur))
	registeredTokens.Set("kBTC", tokens.KBTCToken().RealmTeller(0, cur))

	// Bootstrap flagship markets with VolGuard dynamic-fee hook attached
	m1 := &Market{
		ID:          "GNOT-kUSD",
		BaseAsset:   NativeDenom,
		QuoteAsset:  "kUSD",
		MakerFeeBps: -2, // -2 bps maker rebate
		TakerFeeBps: 10, // 10 bps default taker fee (overridden dynamically by VolGuard hook)
		Creator:     admin,
		Book:        orderbook.NewBook(1_000, 100_000), // tick $0.001, min 0.1 GNOT
		Hook:        volhook.Hook(),
		Active:      true,
	}
	markets.Set(m1.ID, m1)

	m2 := &Market{
		ID:          "kBTC-kUSD",
		BaseAsset:   "kBTC",
		QuoteAsset:  "kUSD",
		MakerFeeBps: -2,
		TakerFeeBps: 10,
		Creator:     admin,
		Book:        orderbook.NewBook(1_000_000, 1_000), // tick $1.00, min 0.001 kBTC
		Hook:        volhook.Hook(),
		Active:      true,
	}
	markets.Set(m2.ID, m2)
}

// CreateMarket permissionlessly deploys a new CLOB trading pair between any two registered assets.
func CreateMarket(cur realm, marketID, baseAsset, quoteAsset string, tickSize, minQty, makerFeeBps, takerFeeBps int64) {
	if marketID == "" {
		panic("dex: marketID required")
	}
	if markets.Has(marketID) {
		panic("dex: market already exists: " + marketID)
	}
	if baseAsset == quoteAsset {
		panic("dex: base and quote assets must differ")
	}
	if !isValidAsset(baseAsset) || !isValidAsset(quoteAsset) {
		panic("dex: base and quote assets must be registered (or ugnot)")
	}
	if takerFeeBps < 0 || takerFeeBps > tickmath.MaxFeeBps {
		panic("dex: takerFeeBps out of bounds")
	}
	if makerFeeBps < tickmath.MinMakerRebateBps || makerFeeBps > tickmath.MaxFeeBps {
		panic("dex: makerFeeBps out of bounds")
	}

	creator := cur.Previous().Address()
	m := &Market{
		ID:          marketID,
		BaseAsset:   baseAsset,
		QuoteAsset:  quoteAsset,
		MakerFeeBps: makerFeeBps,
		TakerFeeBps: takerFeeBps,
		Creator:     creator,
		Book:        orderbook.NewBook(tickSize, minQty),
		Active:      true,
	}
	markets.Set(marketID, m)
	chain.Emit("KestrelMarketCreated", "market", marketID, "base", baseAsset, "quote", quoteAsset)
}

// AttachHook binds an external typed Go MarketHook realm to a market (creator or admin only).
func AttachHook(cur realm, marketID string, h hook.MarketHook) {
	m := mustGetMarket(marketID)
	caller := cur.Previous().Address()
	if caller != m.Creator && caller != admin {
		panic("dex: only market creator or admin can attach hook")
	}
	m.Hook = h
	hookName := "none"
	if h != nil {
		hookName = h.Name()
	}
	chain.Emit("KestrelHookAttached", "market", marketID, "hook", hookName)
}

// PlaceLimitOrder places a limit order (GTC=0, IOC=1, FOK=2, PostOnly=3) with full hook & vault settlement.
func PlaceLimitOrder(cur realm, marketID string, side uint8, price, qty int64, tif uint8) uint64 {
	m := mustGetMarket(marketID)
	if !m.Active {
		panic("dex: market paused")
	}
	trader := cur.Previous().Address()
	height := runtime.ChainHeight()

	// 1. Evaluate attached MarketHook across cross(cur) boundary
	makerFeeBps, takerFeeBps := evaluateBeforeHook(cur, m, trader, side, price, qty, tif, height)

	// 2. Lock worst-case escrow upfront
	var lockedBidTotal int64
	if side == orderbook.SideBid {
		baseCost, err := tickmath.CalcQuoteCostCeil(price, qty)
		if err != nil {
			panic("dex: " + err.Error())
		}
		maxFee, err := tickmath.CalcFeeBps(baseCost, takerFeeBps)
		if err != nil {
			panic("dex: " + err.Error())
		}
		lockedBidTotal = baseCost + maxFee
		lockFunds(trader, m.QuoteAsset, lockedBidTotal)
	} else {
		lockFunds(trader, m.BaseAsset, qty)
	}

	// 3. Execute deterministic CLOB matching
	res, err := m.Book.PlaceLimit(trader, side, price, qty, tif, height)
	if err != nil {
		// Revert escrow lock cleanly by panicking (atomic tx rollback in GnoVM)
		panic("dex: " + err.Error())
	}

	// 4. Settle fills, rebates, refunds, and self-trade cancellations
	settlePlaceResult(cur, m, trader, side, qty, lockedBidTotal, makerFeeBps, takerFeeBps, res)

	chain.Emit(
		"KestrelOrderPlaced",
		"market", marketID,
		"orderId", strconv.FormatUint(res.OrderID, 10),
		"trader", trader.String(),
		"side", strconv.Itoa(int(side)),
		"price", strconv.FormatInt(price, 10),
		"qty", strconv.FormatInt(qty, 10),
		"filledBase", strconv.FormatInt(res.FilledBase, 10),
	)
	return res.OrderID
}

// PlaceMarketOrder sweeps opposing liquidity immediately (IOC semantics).
func PlaceMarketOrder(cur realm, marketID string, side uint8, qty int64) uint64 {
	m := mustGetMarket(marketID)
	if !m.Active {
		panic("dex: market paused")
	}
	trader := cur.Previous().Address()
	height := runtime.ChainHeight()

	makerFeeBps, takerFeeBps := evaluateBeforeHook(cur, m, trader, side, 0, qty, orderbook.TIFIOC, height)

	var lockedBidTotal int64
	if side == orderbook.SideBid {
		// Lock trader's available quote up to worst-case sweep cost; unused portion is refunded below.
		availQuote := AvailableBalance(trader, m.QuoteAsset)
		if availQuote <= 0 {
			panic("dex: insufficient available " + m.QuoteAsset + " for market buy")
		}
		lockedBidTotal = availQuote
		lockFunds(trader, m.QuoteAsset, lockedBidTotal)
	} else {
		lockFunds(trader, m.BaseAsset, qty)
	}

	res, err := m.Book.PlaceMarket(trader, side, qty, height)
	if err != nil {
		panic("dex: " + err.Error())
	}

	settlePlaceResult(cur, m, trader, side, qty, lockedBidTotal, makerFeeBps, takerFeeBps, res)
	return res.OrderID
}

// CancelOrder cancels an open order owned by caller and unlocks all remaining escrow immediately.
func CancelOrder(cur realm, marketID string, orderID uint64) {
	m := mustGetMarket(marketID)
	trader := cur.Previous().Address()
	ord, err := m.Book.Cancel(trader, orderID, runtime.ChainHeight())
	if err != nil {
		panic("dex: " + err.Error())
	}

	if ord.Side == orderbook.SideBid {
		unlockFunds(trader, m.QuoteAsset, ord.LockedQuote)
	} else {
		unlockFunds(trader, m.BaseAsset, ord.Remaining)
	}

	chain.Emit("KestrelOrderCancelled", "market", marketID, "orderId", strconv.FormatUint(orderID, 10), "trader", trader.String())
}

// PlaceGridOrders places a symmetric multi-level market-making grid in a SINGLE atomic transaction.
// Levels strictly below midPrice are placed as Post-Only Bids; levels strictly above midPrice as Post-Only Asks.
func PlaceGridOrders(cur realm, marketID string, lowerPrice, upperPrice, levels, qtyPerLevel int64) int {
	if levels < 2 || levels > 20 {
		panic("dex: grid levels must be between 2 and 20")
	}
	if lowerPrice <= 0 || upperPrice <= lowerPrice {
		panic("dex: invalid grid price bounds")
	}
	m := mustGetMarket(marketID)
	if !m.Active {
		panic("dex: market paused")
	}
	trader := cur.Previous().Address()
	height := runtime.ChainHeight()

	mid := m.Book.MidPrice()
	if mid == 0 {
		mid = tickmath.CalcMidPrice(lowerPrice, upperPrice)
	}
	step := (upperPrice - lowerPrice) / (levels - 1)
	if step < m.Book.TickSize {
		step = m.Book.TickSize
	}

	placed := 0
	for i := int64(0); i < levels; i++ {
		rawPrice := lowerPrice + i*step
		price, err := tickmath.AlignPriceToTick(rawPrice, m.Book.TickSize, false)
		if err != nil || price <= 0 {
			continue
		}
		var side uint8
		if price < mid {
			side = orderbook.SideBid
		} else if price > mid {
			side = orderbook.SideAsk
		} else {
			continue // Skip exact midpoint to avoid crossing
		}

		makerFeeBps, takerFeeBps := evaluateBeforeHook(cur, m, trader, side, price, qtyPerLevel, orderbook.TIFPostOnly, height)

		var lockedBidTotal int64
		if side == orderbook.SideBid {
			cost, err2 := tickmath.CalcQuoteCostCeil(price, qtyPerLevel)
			if err2 != nil {
				panic("dex: " + err2.Error())
			}
			lockedBidTotal = cost
			lockFunds(trader, m.QuoteAsset, lockedBidTotal)
		} else {
			lockFunds(trader, m.BaseAsset, qtyPerLevel)
		}

		res, err3 := m.Book.PlaceLimit(trader, side, price, qtyPerLevel, orderbook.TIFPostOnly, height)
		if err3 != nil {
			// Skip level if Post-Only would cross current spread; unlock funds for this level.
			if side == orderbook.SideBid {
				unlockFunds(trader, m.QuoteAsset, lockedBidTotal)
			} else {
				unlockFunds(trader, m.BaseAsset, qtyPerLevel)
			}
			continue
		}
		settlePlaceResult(cur, m, trader, side, qtyPerLevel, lockedBidTotal, makerFeeBps, takerFeeBps, res)
		placed++
	}
	return placed
}

// GetTWAP returns the manipulation-resistant block-weighted TWAP for marketID.
func GetTWAP(marketID string) int64 {
	m := mustGetMarket(marketID)
	return m.Book.GetTWAP()
}

// --- Internal helpers ---

func evaluateBeforeHook(cur realm, m *Market, trader address, side uint8, price, qty int64, tif uint8, height int64) (makerFeeBps, takerFeeBps int64) {
	makerFeeBps = m.MakerFeeBps
	takerFeeBps = m.TakerFeeBps
	if m.Hook == nil {
		return makerFeeBps, takerFeeBps
	}
	stats := m.Book.Stats()
	dec := m.Hook.BeforeOrder(cross(cur), hook.HookContext{
		MarketID:    m.ID,
		Trader:      trader,
		Side:        side,
		Price:       price,
		Qty:         qty,
		TIF:         tif,
		BestBid:     stats.BestBid,
		BestAsk:     stats.BestAsk,
		LastPrice:   stats.LastPrice,
		BlockHeight: height,
	})
	if !dec.Allow {
		panic("dex: rejected by hook (" + m.Hook.Name() + "): " + dec.Reason)
	}
	if dec.MakerFeeBps != hook.NoFeeOverride && dec.MakerFeeBps >= tickmath.MinMakerRebateBps && dec.MakerFeeBps <= tickmath.MaxFeeBps {
		makerFeeBps = dec.MakerFeeBps
	}
	if dec.TakerFeeBps != hook.NoFeeOverride && dec.TakerFeeBps >= 0 && dec.TakerFeeBps <= tickmath.MaxFeeBps {
		takerFeeBps = dec.TakerFeeBps
	}
	return makerFeeBps, takerFeeBps
}

func settlePlaceResult(cur realm, m *Market, taker address, side uint8, origQty, lockedBidTotal, makerFeeBps, takerFeeBps int64, res *orderbook.PlaceResult) {
	// 1. Unlock any self-trade-cancelled resting maker orders
	for _, cancelled := range res.SelfTradeCancelled {
		if cancelled.Side == orderbook.SideBid {
			unlockFunds(cancelled.Trader, m.QuoteAsset, cancelled.LockedQuote)
		} else {
			unlockFunds(cancelled.Trader, m.BaseAsset, cancelled.Remaining)
		}
	}

	// 2. Settle all matched fills with zero-dust accounting
	remainingBidLock := lockedBidTotal
	remainingAskLock := origQty

	for _, fill := range res.Fills {
		takerFee, err := tickmath.CalcFeeBps(fill.QuoteQty, takerFeeBps)
		if err != nil {
			panic("dex: " + err.Error())
		}
		if takerFee < 0 {
			takerFee = 0
		}

		makerFee, err := tickmath.CalcFeeBps(fill.QuoteQty, makerFeeBps)
		if err != nil {
			panic("dex: " + err.Error())
		}
		// Ensure maker rebate never exceeds taker fee collected on this fill.
		if makerFee < 0 && -makerFee > takerFee {
			makerFee = -takerFee
		}

		if side == orderbook.SideBid {
			// Taker buys base using locked quote; Maker sells locked base for quote.
			totalTakerQuote := fill.QuoteQty + takerFee
			if totalTakerQuote > remainingBidLock {
				panic("dex: insufficient locked quote during fill")
			}
			consumeLocked(taker, m.QuoteAsset, totalTakerQuote)
			remainingBidLock -= totalTakerQuote
			creditAvailable(taker, m.BaseAsset, fill.BaseQty)

			consumeLocked(fill.Maker, m.BaseAsset, fill.BaseQty)
			makerQuoteCredit := fill.QuoteQty - makerFee
			creditAvailable(fill.Maker, m.QuoteAsset, makerQuoteCredit)

			creditProtocolFee(m.QuoteAsset, takerFee+makerFee)
		} else {
			// Taker sells locked base for quote; Maker buys base using locked quote.
			consumeLocked(taker, m.BaseAsset, fill.BaseQty)
			remainingAskLock -= fill.BaseQty
			takerQuoteCredit := fill.QuoteQty - takerFee
			if takerQuoteCredit < 0 {
				takerQuoteCredit = 0
			}
			creditAvailable(taker, m.QuoteAsset, takerQuoteCredit)

			consumeLocked(fill.Maker, m.QuoteAsset, fill.MakerLockedUsed)
			surplus := fill.MakerLockedUsed - fill.QuoteQty
			if makerFee <= 0 {
				// Rebate or zero fee: refund quote surplus + rebate in quote, full base to maker.
				rebate := -makerFee
				creditAvailable(fill.Maker, m.QuoteAsset, surplus+rebate)
				creditAvailable(fill.Maker, m.BaseAsset, fill.BaseQty)
				creditProtocolFee(m.QuoteAsset, takerFee-rebate)
			} else {
				// Positive maker fee on resting bid: collect maker fee in base asset so quote never underflows.
				makerBaseFee, err2 := tickmath.CalcFeeBps(fill.BaseQty, makerFeeBps)
				if err2 != nil {
					panic("dex: " + err2.Error())
				}
				if surplus > 0 {
					creditAvailable(fill.Maker, m.QuoteAsset, surplus)
				}
				creditAvailable(fill.Maker, m.BaseAsset, fill.BaseQty-makerBaseFee)
				creditProtocolFee(m.QuoteAsset, takerFee)
				creditProtocolFee(m.BaseAsset, makerBaseFee)
			}
		}

		chain.Emit(
			"KestrelFill",
			"market", m.ID,
			"tradeId", strconv.FormatUint(fill.TradeID, 10),
			"price", strconv.FormatInt(fill.Price, 10),
			"baseQty", strconv.FormatInt(fill.BaseQty, 10),
			"quoteQty", strconv.FormatInt(fill.QuoteQty, 10),
			"maker", fill.Maker.String(),
			"taker", fill.Taker.String(),
		)

		// Notify attached MarketHook across cross(cur) boundary
		if m.Hook != nil {
			m.Hook.AfterTrade(cross(cur), hook.TradeContext{
				MarketID:    m.ID,
				TradeID:     fill.TradeID,
				Price:       fill.Price,
				BaseQty:     fill.BaseQty,
				QuoteQty:    fill.QuoteQty,
				TakerSide:   fill.TakerSide,
				Maker:       fill.Maker,
				Taker:       fill.Taker,
				BlockHeight: fill.BlockHeight,
			})
		}
	}

	// 3. Reconcile remaining escrow (refund price-improvement / unfilled IOC dust)
	if side == orderbook.SideBid {
		neededForResting := int64(0)
		if res.Resting && res.RestingOrder != nil {
			neededForResting = res.RestingOrder.LockedQuote
		}
		if remainingBidLock > neededForResting {
			unlockFunds(taker, m.QuoteAsset, remainingBidLock-neededForResting)
		}
	} else {
		neededForResting := int64(0)
		if res.Resting && res.RestingOrder != nil {
			neededForResting = res.RestingOrder.Remaining
		}
		if remainingAskLock > neededForResting {
			unlockFunds(taker, m.BaseAsset, remainingAskLock-neededForResting)
		}
	}
}

func mustGetMarket(marketID string) *Market {
	raw := markets.Get(marketID)
	if raw == nil {
		panic("dex: unknown market: " + marketID)
	}
	return raw.(*Market)
}
