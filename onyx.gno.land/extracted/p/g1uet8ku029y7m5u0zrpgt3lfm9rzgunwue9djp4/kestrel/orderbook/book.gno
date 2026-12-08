package orderbook

import (
	"math/overflow"

	"gno.land/p/g1uet8ku029y7m5u0zrpgt3lfm9rzgunwue9djp4/kestrel/tickmath"
	"gno.land/p/nt/avl/v0"
)

// priceLevel stores a FIFO queue of resting orders at a single price tick.
type priceLevel struct {
	price    int64
	totalQty int64
	orders   []*Order
}

// Book is a pure, self-contained CLOB matching engine for a single trading pair.
type Book struct {
	TickSize int64
	MinQty   int64

	bids   *avl.Tree // PadPriceKey(price) -> *priceLevel
	asks   *avl.Tree // PadPriceKey(price) -> *priceLevel
	orders *avl.Tree // PadUint64Key(orderID) -> *Order

	nextOrderID uint64
	nextTradeID uint64

	lastPrice   int64
	volumeBase  int64
	volumeQuote int64

	// Block-weighted TWAP accumulator
	twapCumPrice    int64
	twapTotalBlocks int64
	twapLastHeight  int64
	twapLastMid     int64

	// Bounded recent trade history (newest at end)
	recentTrades []Fill
}

// NewBook constructs an empty CLOB with the given tick size and minimum order lot size.
func NewBook(tickSize, minQty int64) *Book {
	if tickSize <= 0 {
		panic("orderbook: tickSize must be > 0")
	}
	if minQty <= 0 {
		panic("orderbook: minQty must be > 0")
	}
	return &Book{
		TickSize:     tickSize,
		MinQty:       minQty,
		bids:         avl.NewTree(),
		asks:         avl.NewTree(),
		orders:       avl.NewTree(),
		nextOrderID:  1,
		nextTradeID:  1,
		recentTrades: make([]Fill, 0, MaxRecentTrades),
	}
}

// BestBid returns the highest resting bid price, or 0 if no bids exist.
func (b *Book) BestBid() int64 {
	if b.bids.Size() == 0 {
		return 0
	}
	var best int64
	b.bids.ReverseIterate("", "", func(_ string, val any) bool {
		best = val.(*priceLevel).price
		return true
	})
	return best
}

// BestAsk returns the lowest resting ask price, or 0 if no asks exist.
func (b *Book) BestAsk() int64 {
	if b.asks.Size() == 0 {
		return 0
	}
	var best int64
	b.asks.Iterate("", "", func(_ string, val any) bool {
		best = val.(*priceLevel).price
		return true
	})
	return best
}

// MidPrice returns the current bid-ask midpoint, falling back to lastPrice if one-sided.
func (b *Book) MidPrice() int64 {
	bb := b.BestBid()
	ba := b.BestAsk()
	if bb > 0 && ba > 0 {
		return tickmath.CalcMidPrice(bb, ba)
	}
	if b.lastPrice > 0 {
		return b.lastPrice
	}
	return tickmath.CalcMidPrice(bb, ba)
}

// UpdateTWAP advances the block-weighted TWAP oracle up to blockHeight.
func (b *Book) UpdateTWAP(blockHeight int64) {
	mid := b.MidPrice()
	if b.twapLastHeight == 0 {
		b.twapLastHeight = blockHeight
		b.twapLastMid = mid
		return
	}
	if blockHeight > b.twapLastHeight && b.twapLastMid > 0 {
		delta := blockHeight - b.twapLastHeight
		inc, ok := overflow.Mul64(b.twapLastMid, delta)
		if ok {
			if newCum, ok2 := overflow.Add64(b.twapCumPrice, inc); ok2 {
				if newBlocks, ok3 := overflow.Add64(b.twapTotalBlocks, delta); ok3 {
					b.twapCumPrice = newCum
					b.twapTotalBlocks = newBlocks
				}
			}
		}
		b.twapLastHeight = blockHeight
	}
	if mid > 0 {
		b.twapLastMid = mid
	}
}

// GetTWAP returns the block-weighted time-weighted average price, or current mid if uninitialized.
func (b *Book) GetTWAP() int64 {
	if b.twapTotalBlocks > 0 {
		return b.twapCumPrice / b.twapTotalBlocks
	}
	return b.MidPrice()
}

// Stats returns a snapshot of orderbook metrics.
func (b *Book) Stats() BookStats {
	bb := b.BestBid()
	ba := b.BestAsk()
	return BookStats{
		BestBid:     bb,
		BestAsk:     ba,
		MidPrice:    b.MidPrice(),
		SpreadBps:   tickmath.CalcSpreadBps(bb, ba),
		LastPrice:   b.lastPrice,
		TWAP:        b.GetTWAP(),
		VolumeBase:  b.volumeBase,
		VolumeQuote: b.volumeQuote,
		TradeCount:  b.nextTradeID - 1,
		OpenOrders:  b.orders.Size(),
	}
}

// PlaceLimit places a limit order (GTC, IOC, FOK, or Post-Only) into the book,
// executing strict price-time priority matching with self-trade prevention.
func (b *Book) PlaceLimit(trader address, side uint8, price, qty int64, tif uint8, blockHeight int64) (*PlaceResult, error) {
	if side != SideBid && side != SideAsk {
		return nil, ErrInvalidSide
	}
	if tif > TIFPostOnly {
		return nil, ErrInvalidTIF
	}
	if !tickmath.ValidateTick(price, b.TickSize) {
		return nil, ErrInvalidPrice
	}
	if qty < b.MinQty {
		return nil, ErrInvalidQty
	}

	// Post-Only check: reject immediately if order would cross opposing side.
	if tif == TIFPostOnly {
		if side == SideBid {
			ba := b.BestAsk()
			if ba > 0 && price >= ba {
				return nil, ErrPostOnlyWouldCross
			}
		} else {
			bb := b.BestBid()
			if bb > 0 && price <= bb {
				return nil, ErrPostOnlyWouldCross
			}
		}
	}

	// Fill-Or-Kill check: pre-verify fillable non-self liquidity before mutating state.
	if tif == TIFFOK {
		if b.availableFillableQty(trader, side, price) < qty {
			return nil, ErrFOKInsufficientLiquidity
		}
	}

	b.UpdateTWAP(blockHeight)

	orderID := b.nextOrderID
	b.nextOrderID++

	res := &PlaceResult{
		OrderID:       orderID,
		RemainingBase: qty,
	}

	// Match against opposing side unless Post-Only.
	if tif != TIFPostOnly {
		b.match(trader, orderID, side, price, blockHeight, res)
	}

	// Rest remaining quantity on the book if GTC or Post-Only.
	if res.RemainingBase > 0 && (tif == TIFGTC || tif == TIFPostOnly) {
		var lockedQuote int64
		if side == SideBid {
			cost, err := tickmath.CalcQuoteCostCeil(price, res.RemainingBase)
			if err != nil {
				return nil, err
			}
			lockedQuote = cost
		}
		ord := &Order{
			ID:            orderID,
			Trader:        trader,
			Side:          side,
			Price:         price,
			OrigQty:       qty,
			Remaining:     res.RemainingBase,
			LockedQuote:   lockedQuote,
			CreatedHeight: blockHeight,
		}
		b.insertRestingOrder(ord)
		res.Resting = true
		res.RestingOrder = ord
	}

	b.UpdateTWAP(blockHeight)
	return res, nil
}

// PlaceMarket executes an immediate market order sweeping the opposing book (IOC semantics).
func (b *Book) PlaceMarket(trader address, side uint8, qty int64, blockHeight int64) (*PlaceResult, error) {
	if side != SideBid && side != SideAsk {
		return nil, ErrInvalidSide
	}
	if qty < b.MinQty {
		return nil, ErrInvalidQty
	}
	if side == SideBid && b.asks.Size() == 0 {
		return nil, ErrEmptyBook
	}
	if side == SideAsk && b.bids.Size() == 0 {
		return nil, ErrEmptyBook
	}

	b.UpdateTWAP(blockHeight)

	orderID := b.nextOrderID
	b.nextOrderID++

	res := &PlaceResult{
		OrderID:       orderID,
		RemainingBase: qty,
	}

	// limitPrice == 0 signals unbounded market sweep.
	b.match(trader, orderID, side, 0, blockHeight, res)
	b.UpdateTWAP(blockHeight)
	return res, nil
}

// Cancel removes a resting order owned by trader and returns the cancelled order for escrow unlock.
func (b *Book) Cancel(trader address, orderID uint64, blockHeight int64) (*Order, error) {
	key := tickmath.PadUint64Key(orderID)
	raw := b.orders.Get(key)
	if raw == nil {
		return nil, ErrOrderNotFound
	}
	ord := raw.(*Order)
	if ord.Trader != trader {
		return nil, ErrUnauthorized
	}

	b.UpdateTWAP(blockHeight)
	b.removeRestingOrder(ord)
	b.UpdateTWAP(blockHeight)
	return ord, nil
}

// GetOrder returns a resting order by ID, or nil if not found.
func (b *Book) GetOrder(orderID uint64) *Order {
	raw := b.orders.Get(tickmath.PadUint64Key(orderID))
	if raw == nil {
		return nil
	}
	return raw.(*Order)
}

// GetDepth returns up to maxLevels aggregated price levels for bids (descending) and asks (ascending).
func (b *Book) GetDepth(maxLevels int) (bids []Level, asks []Level) {
	if maxLevels <= 0 {
		maxLevels = 12
	}
	if maxLevels > 50 {
		maxLevels = 50
	}

	bids = make([]Level, 0, maxLevels)
	b.bids.ReverseIterate("", "", func(_ string, val any) bool {
		lvl := val.(*priceLevel)
		bids = append(bids, Level{
			Price:      lvl.price,
			TotalQty:   lvl.totalQty,
			OrderCount: len(lvl.orders),
		})
		return len(bids) >= maxLevels
	})

	asks = make([]Level, 0, maxLevels)
	b.asks.Iterate("", "", func(_ string, val any) bool {
		lvl := val.(*priceLevel)
		asks = append(asks, Level{
			Price:      lvl.price,
			TotalQty:   lvl.totalQty,
			OrderCount: len(lvl.orders),
		})
		return len(asks) >= maxLevels
	})

	return bids, asks
}

// GetRecentTrades returns up to limit most recent fills (newest first).
func (b *Book) GetRecentTrades(limit int) []Fill {
	n := len(b.recentTrades)
	if n == 0 {
		return nil
	}
	if limit <= 0 || limit > n {
		limit = n
	}
	out := make([]Fill, 0, limit)
	for i := n - 1; i >= n-limit; i-- {
		out = append(out, b.recentTrades[i])
	}
	return out
}

// GetUserOrders returns up to limit resting orders belonging to trader.
func (b *Book) GetUserOrders(trader address, limit int) []*Order {
	if limit <= 0 {
		limit = 50
	}
	out := make([]*Order, 0)
	b.orders.Iterate("", "", func(_ string, val any) bool {
		ord := val.(*Order)
		if ord.Trader == trader {
			out = append(out, ord)
			if len(out) >= limit {
				return true
			}
		}
		return false
	})
	return out
}

// availableFillableQty pre-scans opposing levels (skipping self-orders) for FOK validation.
func (b *Book) availableFillableQty(trader address, side uint8, limitPrice int64) int64 {
	var total int64
	if side == SideBid {
		b.asks.Iterate("", "", func(_ string, val any) bool {
			lvl := val.(*priceLevel)
			if limitPrice > 0 && lvl.price > limitPrice {
				return true
			}
			for _, ord := range lvl.orders {
				if ord.Trader == trader {
					continue
				}
				if sum, ok := overflow.Add64(total, ord.Remaining); ok {
					total = sum
				} else {
					total = 1<<62 - 1
					return true
				}
			}
			return false
		})
	} else {
		b.bids.ReverseIterate("", "", func(_ string, val any) bool {
			lvl := val.(*priceLevel)
			if limitPrice > 0 && lvl.price < limitPrice {
				return true
			}
			for _, ord := range lvl.orders {
				if ord.Trader == trader {
					continue
				}
				if sum, ok := overflow.Add64(total, ord.Remaining); ok {
					total = sum
				} else {
					total = 1<<62 - 1
					return true
				}
			}
			return false
		})
	}
	return total
}

// match executes price-time priority matching against opposing levels.
func (b *Book) match(taker address, takerOrderID uint64, side uint8, limitPrice, blockHeight int64, res *PlaceResult) {
	var emptyLevelKeys []string

	processLevel := func(key string, val any) bool {
		if res.RemainingBase <= 0 {
			return true
		}
		lvl := val.(*priceLevel)
		if side == SideBid {
			if limitPrice > 0 && lvl.price > limitPrice {
				return true
			}
		} else {
			if limitPrice > 0 && lvl.price < limitPrice {
				return true
			}
		}

		consumed := 0
		for i := 0; i < len(lvl.orders) && res.RemainingBase > 0; i++ {
			makerOrd := lvl.orders[i]

			// Self-Trade Prevention: cancel resting maker order rather than self-matching.
			if makerOrd.Trader == taker {
				lvl.totalQty -= makerOrd.Remaining
				b.orders.Remove(tickmath.PadUint64Key(makerOrd.ID))
				res.SelfTradeCancelled = append(res.SelfTradeCancelled, makerOrd)
				consumed = i + 1
				continue
			}

			fillBase := res.RemainingBase
			if makerOrd.Remaining < fillBase {
				fillBase = makerOrd.Remaining
			}

			quoteQty, err := tickmath.CalcQuoteCost(lvl.price, fillBase)
			if err != nil {
				return true
			}

			// Compute exact maker locked quote consumed (zero-dust accounting for resting bids).
			var makerLockedUsed int64
			if makerOrd.Side == SideBid {
				if fillBase == makerOrd.Remaining {
					makerLockedUsed = makerOrd.LockedQuote
					makerOrd.LockedQuote = 0
				} else {
					newRem := makerOrd.Remaining - fillBase
					newLocked, err2 := tickmath.CalcQuoteCostCeil(makerOrd.Price, newRem)
					if err2 == nil && newLocked <= makerOrd.LockedQuote {
						makerLockedUsed = makerOrd.LockedQuote - newLocked
						makerOrd.LockedQuote = newLocked
					} else {
						makerLockedUsed = quoteQty
						if makerLockedUsed > makerOrd.LockedQuote {
							makerLockedUsed = makerOrd.LockedQuote
						}
						makerOrd.LockedQuote -= makerLockedUsed
					}
				}
			}

			makerOrd.Remaining -= fillBase
			lvl.totalQty -= fillBase
			res.RemainingBase -= fillBase
			res.FilledBase += fillBase
			res.FilledQuote += quoteQty

			tradeID := b.nextTradeID
			b.nextTradeID++

			fill := Fill{
				TradeID:         tradeID,
				MakerOrderID:    makerOrd.ID,
				TakerOrderID:    takerOrderID,
				Maker:           makerOrd.Trader,
				Taker:           taker,
				TakerSide:       side,
				Price:           lvl.price,
				BaseQty:         fillBase,
				QuoteQty:        quoteQty,
				MakerLockedUsed: makerLockedUsed,
				BlockHeight:     blockHeight,
			}
			res.Fills = append(res.Fills, fill)
			b.recordTrade(fill)

			if makerOrd.Remaining == 0 {
				b.orders.Remove(tickmath.PadUint64Key(makerOrd.ID))
				consumed = i + 1
			} else {
				// Partial fill on maker order; taker is now completely filled.
				break
			}
		}

		if consumed > 0 {
			lvl.orders = lvl.orders[consumed:]
		}
		if len(lvl.orders) == 0 {
			emptyLevelKeys = append(emptyLevelKeys, key)
		}
		return res.RemainingBase <= 0
	}

	if side == SideBid {
		b.asks.Iterate("", "", processLevel)
		for _, k := range emptyLevelKeys {
			b.asks.Remove(k)
		}
	} else {
		b.bids.ReverseIterate("", "", processLevel)
		for _, k := range emptyLevelKeys {
			b.bids.Remove(k)
		}
	}
}

func (b *Book) insertRestingOrder(ord *Order) {
	tree := b.bids
	if ord.Side == SideAsk {
		tree = b.asks
	}
	pKey := tickmath.PadPriceKey(ord.Price)
	var lvl *priceLevel
	if raw := tree.Get(pKey); raw != nil {
		lvl = raw.(*priceLevel)
	} else {
		lvl = &priceLevel{
			price:  ord.Price,
			orders: make([]*Order, 0, 4),
		}
		tree.Set(pKey, lvl)
	}
	lvl.orders = append(lvl.orders, ord)
	lvl.totalQty += ord.Remaining
	b.orders.Set(tickmath.PadUint64Key(ord.ID), ord)
}

func (b *Book) removeRestingOrder(ord *Order) {
	b.orders.Remove(tickmath.PadUint64Key(ord.ID))
	tree := b.bids
	if ord.Side == SideAsk {
		tree = b.asks
	}
	pKey := tickmath.PadPriceKey(ord.Price)
	raw := tree.Get(pKey)
	if raw == nil {
		return
	}
	lvl := raw.(*priceLevel)
	for i, o := range lvl.orders {
		if o.ID == ord.ID {
			lvl.orders = append(lvl.orders[:i], lvl.orders[i+1:]...)
			lvl.totalQty -= ord.Remaining
			break
		}
	}
	if len(lvl.orders) == 0 {
		tree.Remove(pKey)
	}
}

func (b *Book) recordTrade(fill Fill) {
	b.lastPrice = fill.Price
	if sum, ok := overflow.Add64(b.volumeBase, fill.BaseQty); ok {
		b.volumeBase = sum
	}
	if sum, ok := overflow.Add64(b.volumeQuote, fill.QuoteQty); ok {
		b.volumeQuote = sum
	}
	if len(b.recentTrades) >= MaxRecentTrades {
		// Drop oldest trade to keep memory O(1) bounded.
		b.recentTrades = append(b.recentTrades[1:], fill)
	} else {
		b.recentTrades = append(b.recentTrades, fill)
	}
}
