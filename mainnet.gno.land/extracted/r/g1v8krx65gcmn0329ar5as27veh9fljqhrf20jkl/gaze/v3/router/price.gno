// Price source of the vault.
//
// A vault fill reads the pool's trailing window (amm.VaultWindow): the highest
// and the lowest YES probability and the least reserve of either side over the
// last 1,800 seconds, including the current reserves (VAULT-SPEC D7). A side
// sells only while the window is ready, which needs 1,800 seconds of two-sided
// liquidity, and while that least reserve covers every share the side has for
// sale, one share of depth per share. It sells at its trailing high plus half
// the spread, capped at par: the YES side at the YES high, rounded up, and the
// NO side at 10000 minus the YES low, rounded down before the complement. The
// invoice of the whole shares rounds up. Quotes and fills apply the same rule
// (vaultOffer), so a quote on the pool state of a fill reports the fill.
//
// The checkpoints below record the pool's accumulator of the YES probability,
// which gives the time weighted price of TwapPriceBps. A window [t_a, t_b]
// qualifies when t_a is a recorded checkpoint and MinTwapInterval <= t_b - t_a
// <= 2 * MinTwapInterval. Before the close t_b is the block time; after it, the
// market's close time. p is (C(t_b) - C(t_a)) / (t_b - t_a), where C is the
// pool's YES accumulator, converted to basis points and clamped to [1, 9999].
// The price is informational: no vault fill, quote or budget split reads it.
package router

import (
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/errors"

	poolmath "gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/p/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/math"
	"gno.land/p/onbloc/uint256/v0"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/amm"
	"gno.land/r/g1v8krx65gcmn0329ar5as27veh9fljqhrf20jkl/gaze/v3/pamm"
)

// checkpoint is one observation of a market's pool: the block time and the YES
// accumulator at that time. It holds no price.
type checkpoint struct {
	Time       int64
	Cumulative *uint256.Uint
}

// checkpointLog holds the recent checkpoints of a market, oldest first.
type checkpointLog struct {
	list []checkpoint
}

func getCheckpoints(marketId string) *checkpointLog {
	v := checkpoints.Get(marketId)
	if v == nil {
		errors.Fail(errors.State, "market is not bootstrapped")
	}
	return v.(*checkpointLog)
}

// recordCheckpoint records the YES accumulator of a market's pool at the block
// time. The router calls it at bootstrap and on every call that acts on the
// market, and UpdateTwap lets anyone add one. It records at most one checkpoint
// per block, none after the close, where the window ends at the close, and none
// while the pool holds no liquidity, because the accumulator does not advance
// then.
//
// The log stays at most four checkpoints long. A new checkpoint replaces the
// newest one when the checkpoint before that lies within MinTwapInterval of
// the new one, and checkpoints older than 2 * MinTwapInterval are dropped.
// Replacing keeps consecutive checkpoints at most MinTwapInterval apart when
// the market has a checkpoint at least every MinTwapInterval seconds, so from
// MinTwapInterval after the first checkpoint on, every window end t_b has a
// checkpoint in [t_b - 2 * MinTwapInterval, t_b - MinTwapInterval]. Two
// checkpoints that are two places apart in the log are always more than
// MinTwapInterval apart, which bounds the log.
func recordCheckpoint(marketId string) {
	log := getCheckpoints(marketId)
	now := nowUnix()
	n := len(log.list)
	if n > 0 && log.list[n-1].Time == now {
		return
	}
	if !pamm.TradingOpen(marketId) {
		return
	}
	poolId, _ := poolFor(marketId)
	r0, r1 := amm.Reserves(poolId)
	if r0.IsZero() || r1.IsZero() {
		return
	}
	list := log.list
	if n >= 2 && now-list[n-2].Time <= MinTwapInterval {
		list = list[:n-1]
	}
	kept := make([]checkpoint, 0, len(list)+1)
	for _, c := range list {
		if now-c.Time <= 2*MinTwapInterval {
			kept = append(kept, c)
		}
	}
	log.list = append(kept, checkpoint{Time: now, Cumulative: amm.CumulativeAt(poolId)})
}

// windowPrice returns p over the newest qualifying window that ends at end,
// where cumulative is the pool's YES accumulator at end. ok is false when no
// checkpoint lies in [end - 2 * MinTwapInterval, end - MinTwapInterval].
func windowPrice(marketId string, end int64, cumulative *uint256.Uint) (int64, bool) {
	log := getCheckpoints(marketId)
	for i := len(log.list) - 1; i >= 0; i-- {
		c := log.list[i]
		age := end - c.Time
		if age < MinTwapInterval {
			continue
		}
		if age > 2*MinTwapInterval {
			break
		}
		return ClampPrice(poolmath.TwapBetween(c.Cumulative, cumulative, c.Time, end)), true
	}
	return 0, false
}

// openPrice returns p for a use before the close, over a window that ends at
// the block time.
func openPrice(marketId string) (int64, bool) {
	poolId, _ := poolFor(marketId)
	return windowPrice(marketId, nowUnix(), amm.CumulativeAt(poolId))
}

// closePrice returns p after the close, over a window that ends at the
// market's close time. The pool keeps its accumulator at the close even when
// liquidity moves after it, so trades and checkpoints after the close change
// nothing.
func closePrice(marketId string) (int64, bool) {
	poolId, _ := poolFor(marketId)
	return windowPrice(marketId, pamm.GetMarket(marketId).Close, amm.CumulativeAtClose(poolId))
}

// vaultOffer returns the price in basis points at which one side of a market's
// vault sells now, and the shares it offers at that price: what the side has
// for sale, all but one share while it has a deposit (VAULT-SPEC D3). It
// offers nothing once the market stops trading, while the pool's window is not
// ready, or while the least reserve of either side over the window is below
// those shares, so removing pool liquidity takes the offer away at once. The
// YES side sells at the window's YES high and the NO side at 10000 minus its
// YES low, each plus half the spread and capped at par (buyPrice).
func vaultOffer(marketId string, isYes bool) (int64, *uint256.Uint) {
	available := getVault(marketId).side(isYes).forSale()
	if available.IsZero() || !pamm.TradingOpen(marketId) {
		return 0, zero()
	}
	poolId, _ := poolFor(marketId)
	yesHigh, yesLow, depth, ready := amm.VaultWindow(poolId)
	if !ready || depth.Lt(available) {
		return 0, zero()
	}
	high := yesHigh
	if !isYes {
		high = math.BPS - yesLow
	}
	return buyPrice(high), available
}

// TwapPriceBps returns the time weighted YES price p of a market in basis
// points, in [1, 9999], or 0 when no window qualifies. While the market trades
// the window ends at the block time; after the close it ends at the close, and
// trades and liquidity moves after the close do not change it. It is
// informational: the vault prices from the pool's trailing window (vaultOffer),
// and the budget splits by the lifetime price (budget.gno).
func TwapPriceBps(marketId string) int64 {
	requireBootstrapped(marketId)
	var p int64
	var ok bool
	if pamm.TradingOpen(marketId) {
		p, ok = openPrice(marketId)
	} else {
		p, ok = closePrice(marketId)
	}
	if !ok {
		return 0
	}
	return p
}

// UpdateTwap records a checkpoint of the market's pool accumulator, as every
// router call that acts on the market does, and returns TwapPriceBps. Anyone
// may call it. A market that gets a checkpoint at least every MinTwapInterval
// seconds always has a price; after a longer gap it has one again
// MinTwapInterval seconds after the next checkpoint.
func UpdateTwap(cur realm, marketId string) int64 {
	requireBootstrapped(marketId)
	recordCheckpoint(marketId)
	return TwapPriceBps(marketId)
}
