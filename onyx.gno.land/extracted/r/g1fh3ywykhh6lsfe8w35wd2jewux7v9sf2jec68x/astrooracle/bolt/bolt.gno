// Package bolt implements Astro Bolt 2-phase commit-then-reveal perpetual
// order settlement backed by M-of-N Ed25519 signed high-frequency streams.
package bolt

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle"
)

const (
	MinDelayBlocks      int64  = 1
	MaxSettleWindowSec  int64  = 180
	MaxTickAgeSec       int64  = 60
	MinLeverageBps      uint64 = 10000  // 1.00x
	MaxLeverageBps      uint64 = 500000 // 50.00x
	MaxSlippageLimitBps uint64 = 2000   // 20.00%
	MaxHistoryOrders    int    = 32
)

// BoltOrder captures a single 2-phase commit -> Bolt stream settlement lifecycle.
type BoltOrder struct {
	OrderID        uint64
	Trader         address
	FeedID         string
	Side           string
	SizeUSD        uint64 // scaled by 1e8
	LeverageBps    uint64 // 10000 = 1x
	RefPrice       uint64 // scaled by 1e8
	MaxSlippageBps uint64
	CommitHeight   int64
	CommitTime     int64
	Status         string // COMMITTED | SETTLED | CANCELLED
	FillPrice      uint64
	NotionalBase   uint64 // scaled by 1e8 base asset units
	FillTimestamp  int64
	FillHeight     int64
	StreamSeq      uint64
}

var (
	orders         map[string]*BoltOrder
	recentOrderIDs []uint64
	lastStreamSeq  map[string]uint64
	nextOrderID    uint64
	settledCount   uint64
)

func init(cur realm) {
	_ = cur
	orders = make(map[string]*BoltOrder)
	lastStreamSeq = make(map[string]uint64)
}

func orderKey(id uint64) string {
	return strconv.FormatUint(id, 10)
}

func normalizeSide(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "LONG" || s == "long" || s == "Long" {
		return "LONG"
	}
	if s == "SHORT" || s == "short" || s == "Short" {
		return "SHORT"
	}
	return ""
}

// CommitPerpOrder records a trader's order commitment at block N before reveal settlement at block >= N+1.
func CommitPerpOrder(cur realm, feedID, side string, sizeUSD, leverageBps, refPrice, maxSlippageBps uint64) uint64 {
	normSide := normalizeSide(side)
	if strings.TrimSpace(feedID) == "" || len(feedID) > 64 {
		panic("bolt: invalid feed_id")
	}
	if normSide == "" {
		panic("bolt: side must be LONG or SHORT")
	}
	if sizeUSD == 0 || refPrice == 0 {
		panic("bolt: sizeUSD and refPrice must be positive")
	}
	if leverageBps < MinLeverageBps || leverageBps > MaxLeverageBps {
		panic("bolt: leverage out of range [10000, 500000]")
	}
	if maxSlippageBps > MaxSlippageLimitBps {
		panic("bolt: maxSlippageBps exceeds 2000 bps")
	}

	nextOrderID++
	id := nextOrderID
	trader := cur.Previous().Address()
	height := runtime.ChainHeight()
	now := time.Now().Unix()

	orders[orderKey(id)] = &BoltOrder{
		OrderID:        id,
		Trader:         trader,
		FeedID:         feedID,
		Side:           normSide,
		SizeUSD:        sizeUSD,
		LeverageBps:    leverageBps,
		RefPrice:       refPrice,
		MaxSlippageBps: maxSlippageBps,
		CommitHeight:   height,
		CommitTime:     now,
		Status:         "COMMITTED",
	}

	recentOrderIDs = append(recentOrderIDs, id)
	if len(recentOrderIDs) > MaxHistoryOrders {
		dropID := recentOrderIDs[0]
		recentOrderIDs = recentOrderIDs[1:]
		if old, exists := orders[orderKey(dropID)]; exists && old.Status != "COMMITTED" {
			delete(orders, orderKey(dropID))
		}
	}

	chain.Emit(
		"BoltOrderCommitted",
		"order_id", strconv.FormatUint(id, 10),
		"trader", trader.String(),
		"feed_id", feedID,
		"side", normSide,
		"size_usd", strconv.FormatUint(sizeUSD, 10),
		"commit_height", strconv.FormatInt(height, 10),
	)
	return id
}

// SettlePerpOrderWithBolt verifies a post-commit M-of-N Bolt tick atomically, enforces causality & slippage, and settles the order.
func SettlePerpOrderWithBolt(cur realm, orderID, streamSeq uint64, packedObs string) (uint64, uint64) {
	order, ok := orders[orderKey(orderID)]
	if !ok {
		panic("bolt: order not found")
	}
	if order.Status != "COMMITTED" {
		panic("bolt: order is not in COMMITTED state")
	}

	height := runtime.ChainHeight()
	if height < order.CommitHeight+MinDelayBlocks {
		panic("bolt: minimum 1-block commit-reveal delay not satisfied")
	}

	now := time.Now().Unix()
	if now > order.CommitTime+MaxSettleWindowSec {
		panic("bolt: settlement window expired")
	}

	if streamSeq > 0 && streamSeq <= lastStreamSeq[order.FeedID] {
		panic("bolt: non-monotonic stream sequence")
	}

	if strings.TrimSpace(packedObs) != "" {
		oracle.UpdatePricePacked(cross(cur), order.FeedID, packedObs)
	}

	pd, err := oracle.GetPriceStrict(order.FeedID, MaxTickAgeSec)
	if err != nil {
		panic(err)
	}

	if pd.Timestamp < order.CommitTime {
		panic("bolt: oracle tick precedes order commit timestamp")
	}

	slippage := types.DeviationBps(order.RefPrice, pd.Price)
	if slippage > order.MaxSlippageBps {
		panic("bolt: fill price exceeds max slippage guard")
	}

	baseUnits, ok := types.MulDiv64(order.SizeUSD, 100000000, pd.Price)
	if !ok || baseUnits == 0 {
		panic("bolt: notional base calculation overflow")
	}

	order.Status = "SETTLED"
	order.FillPrice = pd.Price
	order.NotionalBase = baseUnits
	order.FillTimestamp = pd.Timestamp
	order.FillHeight = height
	order.StreamSeq = streamSeq
	if streamSeq > lastStreamSeq[order.FeedID] {
		lastStreamSeq[order.FeedID] = streamSeq
	}
	settledCount++

	chain.Emit(
		"BoltOrderSettled",
		"order_id", strconv.FormatUint(orderID, 10),
		"feed_id", order.FeedID,
		"fill_price", strconv.FormatUint(pd.Price, 10),
		"notional_base", strconv.FormatUint(baseUnits, 10),
		"stream_seq", strconv.FormatUint(streamSeq, 10),
	)
	return pd.Price, baseUnits
}

// CancelExpiredOrder allows the trader (anytime) or anyone (after expiry) to cancel an unsettled order.
func CancelExpiredOrder(cur realm, orderID uint64) {
	order, ok := orders[orderKey(orderID)]
	if !ok {
		panic("bolt: order not found")
	}
	if order.Status != "COMMITTED" {
		panic("bolt: order is not cancellable")
	}
	caller := cur.Previous().Address()
	now := time.Now().Unix()
	if caller != order.Trader && now <= order.CommitTime+MaxSettleWindowSec {
		panic("bolt: only trader may cancel before settlement window expires")
	}
	order.Status = "CANCELLED"
	chain.Emit("BoltOrderCancelled", "order_id", strconv.FormatUint(orderID, 10))
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	return strings.ReplaceAll(s, `"`, `\"`)
}

// ExportBoltJSON returns structured JSON telemetry for Web UI and @astrooracle/sdk consumers.
func ExportBoltJSON() string {
	var b strings.Builder
	b.WriteString(`{"min_delay_blocks":`)
	b.WriteString(strconv.FormatInt(MinDelayBlocks, 10))
	b.WriteString(`,"max_settle_window_sec":`)
	b.WriteString(strconv.FormatInt(MaxSettleWindowSec, 10))
	b.WriteString(`,"max_tick_age_sec":`)
	b.WriteString(strconv.FormatInt(MaxTickAgeSec, 10))
	b.WriteString(`,"total_orders":`)
	b.WriteString(strconv.FormatUint(nextOrderID, 10))
	b.WriteString(`,"settled_count":`)
	b.WriteString(strconv.FormatUint(settledCount, 10))
	b.WriteString(`,"orders":[`)

	first := true
	for i := len(recentOrderIDs) - 1; i >= 0; i-- {
		o, ok := orders[orderKey(recentOrderIDs[i])]
		if !ok {
			continue
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"order_id":`)
		b.WriteString(strconv.FormatUint(o.OrderID, 10))
		b.WriteString(`,"trader":"`)
		b.WriteString(escapeJSON(o.Trader.String()))
		b.WriteString(`","feed_id":"`)
		b.WriteString(escapeJSON(o.FeedID))
		b.WriteString(`","side":"`)
		b.WriteString(o.Side)
		b.WriteString(`","size_usd":`)
		b.WriteString(strconv.FormatUint(o.SizeUSD, 10))
		b.WriteString(`,"leverage_bps":`)
		b.WriteString(strconv.FormatUint(o.LeverageBps, 10))
		b.WriteString(`,"ref_price":`)
		b.WriteString(strconv.FormatUint(o.RefPrice, 10))
		b.WriteString(`,"max_slippage_bps":`)
		b.WriteString(strconv.FormatUint(o.MaxSlippageBps, 10))
		b.WriteString(`,"commit_height":`)
		b.WriteString(strconv.FormatInt(o.CommitHeight, 10))
		b.WriteString(`,"commit_time":`)
		b.WriteString(strconv.FormatInt(o.CommitTime, 10))
		b.WriteString(`,"status":"`)
		b.WriteString(o.Status)
		b.WriteString(`","fill_price":`)
		b.WriteString(strconv.FormatUint(o.FillPrice, 10))
		b.WriteString(`,"notional_base":`)
		b.WriteString(strconv.FormatUint(o.NotionalBase, 10))
		b.WriteString(`,"fill_timestamp":`)
		b.WriteString(strconv.FormatInt(o.FillTimestamp, 10))
		b.WriteString(`,"fill_height":`)
		b.WriteString(strconv.FormatInt(o.FillHeight, 10))
		b.WriteString(`,"stream_seq":`)
		b.WriteString(strconv.FormatUint(o.StreamSeq, 10))
		b.WriteByte('}')
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb overview of Astro Bolt Commit->Reveal Perp Settlements.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Astro Bolt - Perp Commit-Reveal Settlement\n\n")
	b.WriteString("- **Min Commit-Reveal Delay:** " + strconv.FormatInt(MinDelayBlocks, 10) + " block(s)\n")
	b.WriteString("- **Settle Window:** " + strconv.FormatInt(MaxSettleWindowSec, 10) + "s\n")
	b.WriteString("- **Total Orders:** " + strconv.FormatUint(nextOrderID, 10) + "\n")
	b.WriteString("- **Settled Orders:** " + strconv.FormatUint(settledCount, 10) + "\n\n")

	if len(recentOrderIDs) == 0 {
		b.WriteString("_No Bolt orders committed yet._\n")
		return b.String()
	}

	b.WriteString("| Order | Feed | Side | Size USD | Fill Price | Seq | Status |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for i := len(recentOrderIDs) - 1; i >= 0; i-- {
		o, ok := orders[orderKey(recentOrderIDs[i])]
		if !ok {
			continue
		}
		fillStr := "-"
		if o.FillPrice > 0 {
			fillStr = "$" + types.FormatFixed(o.FillPrice, types.DefaultDecimals)
		}
		b.WriteString(
			"| #" + strconv.FormatUint(o.OrderID, 10) +
				" | " + o.FeedID +
				" | " + o.Side +
				" | $" + types.FormatFixed(o.SizeUSD, types.DefaultDecimals) +
				" | " + fillStr +
				" | " + strconv.FormatUint(o.StreamSeq, 10) +
				" | " + o.Status + " |\n",
		)
	}
	return b.String()
}
