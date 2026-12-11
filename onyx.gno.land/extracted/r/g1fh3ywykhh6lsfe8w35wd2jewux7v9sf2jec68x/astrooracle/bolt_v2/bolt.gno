// Package bolt_v2 implements the hardened 2-phase commit-then-reveal settlement
// reference realm backed by oracle_v2 high-frequency M-of-N Ed25519 streams.
package bolt_v2

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/types_v2"
	"gno.land/r/g1fh3ywykhh6lsfe8w35wd2jewux7v9sf2jec68x/astrooracle/oracle_v2"
)

const (
	MinDelayBlocks     int64  = 1
	MaxSettleWindowSec int64  = 180
	MaxTickAgeSec      int64  = 60
	MinLeverageBps     uint64 = 10000  // 1.00x
	MaxLeverageBps     uint64 = 500000 // 50.00x
	MaxRecentHistory   int    = 32
)

// BoltOrder captures a single 2-phase commit -> Bolt stream settlement lifecycle.
type BoltOrder struct {
	OrderID         uint64
	Trader          address
	FeedID          string
	Side            string
	SizeUSD         uint64 // scaled by 1e8
	LeverageBps     uint64 // 10000 = 1x
	AcceptablePrice uint64 // directional limit scaled by 1e8
	CommitHeight    int64
	CommitTime      int64
	Status          string // COMMITTED | SETTLED | CANCELLED
	FillPrice       uint64
	NotionalBase    uint64 // scaled by 1e8 base asset units
	FillTimestamp   int64
	FillHeight      int64
}

var (
	activeOrders   map[string]*BoltOrder
	recentHistory  [MaxRecentHistory]BoltOrder
	histHead       int
	histCount      int
	nextOrderID    uint64
	settledCount   uint64
	cancelledCount uint64
)

func init(cur realm) {
	_ = cur
	activeOrders = make(map[string]*BoltOrder)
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

func pushHistory(o BoltOrder) {
	recentHistory[histHead] = o
	histHead = (histHead + 1) % MaxRecentHistory
	if histCount < MaxRecentHistory {
		histCount++
	}
}

func recentOrdersList() []BoltOrder {
	if histCount == 0 {
		return nil
	}
	out := make([]BoltOrder, histCount)
	for i := 0; i < histCount; i++ {
		idx := (histHead - 1 - i + MaxRecentHistory) % MaxRecentHistory
		out[i] = recentHistory[idx]
	}
	return out
}

func activeOrdersList() []*BoltOrder {
	ids := make([]uint64, 0, len(activeOrders))
	for _, o := range activeOrders {
		ids = append(ids, o.OrderID)
	}
	for i := 1; i < len(ids); i++ {
		key := ids[i]
		j := i - 1
		for j >= 0 && ids[j] > key {
			ids[j+1] = ids[j]
			j--
		}
		ids[j+1] = key
	}
	out := make([]*BoltOrder, 0, len(ids))
	for _, id := range ids {
		out = append(out, activeOrders[orderKey(id)])
	}
	return out
}

// CommitOrder records a trader's order commitment at block N before reveal settlement at block >= N+1.
func CommitOrder(cur realm, feedID, side string, sizeUSD, leverageBps, acceptablePrice uint64) uint64 {
	normSide := normalizeSide(side)
	if strings.TrimSpace(feedID) == "" || len(feedID) > 64 {
		panic("bolt_v2: invalid feed_id")
	}
	if _, err := oracle_v2.GetFeedConfig(feedID); err != nil {
		panic(err)
	}
	if normSide == "" {
		panic("bolt_v2: side must be LONG or SHORT")
	}
	if sizeUSD == 0 || acceptablePrice == 0 {
		panic("bolt_v2: sizeUSD and acceptablePrice must be positive")
	}
	if leverageBps < MinLeverageBps || leverageBps > MaxLeverageBps {
		panic("bolt_v2: leverage out of range [10000, 500000]")
	}

	nextOrderID++
	id := nextOrderID
	trader := cur.Previous().Address()
	height := runtime.ChainHeight()
	now := time.Now().Unix()

	activeOrders[orderKey(id)] = &BoltOrder{
		OrderID:         id,
		Trader:          trader,
		FeedID:          feedID,
		Side:            normSide,
		SizeUSD:         sizeUSD,
		LeverageBps:     leverageBps,
		AcceptablePrice: acceptablePrice,
		CommitHeight:    height,
		CommitTime:      now,
		Status:          "COMMITTED",
	}

	chain.Emit(
		"BoltOrderCommitted",
		"order_id", strconv.FormatUint(id, 10),
		"trader", trader.String(),
		"feed_id", feedID,
		"side", normSide,
		"size_usd", strconv.FormatUint(sizeUSD, 10),
		"acceptable_price", strconv.FormatUint(acceptablePrice, 10),
		"commit_height", strconv.FormatInt(height, 10),
		"commit_time", strconv.FormatInt(now, 10),
	)
	return id
}

// SettleOrder verifies a post-commit M-of-N Bolt tick concurrently-safely, enforces causality and directional slippage, settles, and deletes active storage to reclaim deposit.
func SettleOrder(cur realm, orderID uint64, packedObs string) (uint64, uint64) {
	key := orderKey(orderID)
	order, ok := activeOrders[key]
	if !ok {
		panic("bolt_v2: active order not found")
	}
	if order.Status != "COMMITTED" {
		panic("bolt_v2: order is not in COMMITTED state")
	}

	height := runtime.ChainHeight()
	if height < order.CommitHeight+MinDelayBlocks {
		panic("bolt_v2: minimum 1-block commit-reveal delay not satisfied")
	}

	now := time.Now().Unix()
	if now > order.CommitTime+MaxSettleWindowSec {
		panic("bolt_v2: settlement window expired")
	}
	if strings.TrimSpace(packedObs) == "" {
		panic("bolt_v2: packed signed Bolt tick is required")
	}

	// Strictly enforce pd.Timestamp > CommitTime and avoid ErrReplayTimestamp across parallel same-block settles.
	pd, err := oracle_v2.VerifyAndUpdateIfNewer(
		cross(cur),
		order.FeedID,
		packedObs,
		order.CommitTime+1,
		MaxTickAgeSec,
	)
	if err != nil {
		panic(err)
	}
	if pd.Timestamp > order.CommitTime+MaxSettleWindowSec {
		panic("bolt_v2: tick timestamp exceeds settlement window")
	}

	// Directional slippage protection: favorable price movements always pass.
	if order.Side == "LONG" && pd.Price > order.AcceptablePrice {
		panic("bolt_v2: LONG fill price exceeds acceptable max price")
	}
	if order.Side == "SHORT" && pd.Price < order.AcceptablePrice {
		panic("bolt_v2: SHORT fill price below acceptable min price")
	}

	baseUnits, mulOk := types_v2.MulDiv64(order.SizeUSD, 100000000, pd.Price)
	if !mulOk || baseUnits == 0 {
		panic("bolt_v2: notional base calculation overflow")
	}

	order.Status = "SETTLED"
	order.FillPrice = pd.Price
	order.NotionalBase = baseUnits
	order.FillTimestamp = pd.Timestamp
	order.FillHeight = height

	settled := *order
	delete(activeOrders, key)
	pushHistory(settled)
	settledCount++

	chain.Emit(
		"BoltOrderSettled",
		"order_id", key,
		"feed_id", settled.FeedID,
		"fill_price", strconv.FormatUint(pd.Price, 10),
		"notional_base", strconv.FormatUint(baseUnits, 10),
		"fill_timestamp", strconv.FormatInt(pd.Timestamp, 10),
	)
	return pd.Price, baseUnits
}

// CancelExpiredOrder cancels an unsettled order only after MaxSettleWindowSec has elapsed (prevents free-option/last-look cancels).
func CancelExpiredOrder(cur realm, orderID uint64) {
	_ = cur
	key := orderKey(orderID)
	order, ok := activeOrders[key]
	if !ok {
		panic("bolt_v2: active order not found")
	}
	now := time.Now().Unix()
	if now <= order.CommitTime+MaxSettleWindowSec {
		panic("bolt_v2: cannot cancel before settlement window expires")
	}

	order.Status = "CANCELLED"
	cancelled := *order
	delete(activeOrders, key)
	pushHistory(cancelled)
	cancelledCount++

	chain.Emit("BoltOrderCancelled", "order_id", key)
}

// GetActiveOrder returns a value copy of a still-open order if present.
func GetActiveOrder(orderID uint64) (BoltOrder, bool) {
	o, ok := activeOrders[orderKey(orderID)]
	if !ok {
		return BoltOrder{}, false
	}
	return *o, true
}

// ActiveOrderCount returns the count of active unsettled orders currently stored in state.
func ActiveOrderCount() int {
	return len(activeOrders)
}

func writeOrderJSON(b *strings.Builder, o BoltOrder) {
	b.WriteString(`{"order_id":`)
	b.WriteString(strconv.FormatUint(o.OrderID, 10))
	b.WriteString(`,"trader":"`)
	b.WriteString(types_v2.EscapeJSON(o.Trader.String()))
	b.WriteString(`","feed_id":"`)
	b.WriteString(types_v2.EscapeJSON(o.FeedID))
	b.WriteString(`","side":"`)
	b.WriteString(o.Side)
	b.WriteString(`","size_usd":`)
	b.WriteString(strconv.FormatUint(o.SizeUSD, 10))
	b.WriteString(`,"leverage_bps":`)
	b.WriteString(strconv.FormatUint(o.LeverageBps, 10))
	b.WriteString(`,"acceptable_price":`)
	b.WriteString(strconv.FormatUint(o.AcceptablePrice, 10))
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
	b.WriteByte('}')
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
	b.WriteString(`,"active_count":`)
	b.WriteString(strconv.Itoa(len(activeOrders)))
	b.WriteString(`,"settled_count":`)
	b.WriteString(strconv.FormatUint(settledCount, 10))
	b.WriteString(`,"cancelled_count":`)
	b.WriteString(strconv.FormatUint(cancelledCount, 10))

	b.WriteString(`,"active_orders":[`)
	actives := activeOrdersList()
	for i, o := range actives {
		if i > 0 {
			b.WriteByte(',')
		}
		writeOrderJSON(&b, *o)
	}
	b.WriteString(`],"recent_orders":[`)
	recents := recentOrdersList()
	for i, o := range recents {
		if i > 0 {
			b.WriteByte(',')
		}
		writeOrderJSON(&b, o)
	}
	b.WriteString(`]}`)
	return b.String()
}

// Render presents a GnoWeb overview of Astro Bolt v2 Commit-Reveal Settlements.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Astro Bolt v2 - Hardened Commit-Reveal Settlement\n\n")
	b.WriteString("- **Min Commit-Reveal Delay:** " + strconv.FormatInt(MinDelayBlocks, 10) + " block(s)\n")
	b.WriteString("- **Settle Window:** " + strconv.FormatInt(MaxSettleWindowSec, 10) + "s\n")
	b.WriteString("- **Total Orders:** " + strconv.FormatUint(nextOrderID, 10) + "\n")
	b.WriteString("- **Active Orders:** " + strconv.Itoa(len(activeOrders)) + "\n")
	b.WriteString("- **Settled Orders:** " + strconv.FormatUint(settledCount, 10) + "\n")
	b.WriteString("- **Cancelled Orders:** " + strconv.FormatUint(cancelledCount, 10) + "\n\n")

	recents := recentOrdersList()
	if len(recents) == 0 && len(activeOrders) == 0 {
		b.WriteString("_No Bolt v2 orders committed yet._\n")
		return b.String()
	}

	b.WriteString("| Order | Feed | Side | Size USD | Fill Price | Status |\n")
	b.WriteString("| :--- | :--- | :--- | :--- | :--- | :--- |\n")
	for _, o := range activeOrdersList() {
		b.WriteString(
			"| #" + strconv.FormatUint(o.OrderID, 10) +
				" | " + o.FeedID +
				" | " + o.Side +
				" | $" + types_v2.FormatFixed(o.SizeUSD, types_v2.DefaultDecimals) +
				" | - | " + o.Status + " |\n",
		)
	}
	for _, o := range recents {
		fillStr := "-"
		if o.FillPrice > 0 {
			fillStr = "$" + types_v2.FormatFixed(o.FillPrice, types_v2.DefaultDecimals)
		}
		b.WriteString(
			"| #" + strconv.FormatUint(o.OrderID, 10) +
				" | " + o.FeedID +
				" | " + o.Side +
				" | $" + types_v2.FormatFixed(o.SizeUSD, types_v2.DefaultDecimals) +
				" | " + fillStr +
				" | " + o.Status + " |\n",
		)
	}
	return b.String()
}
