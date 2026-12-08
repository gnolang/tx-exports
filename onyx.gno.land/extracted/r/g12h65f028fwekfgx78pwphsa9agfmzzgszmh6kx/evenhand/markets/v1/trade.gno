package markets

import (
	"chain/runtime"
	"math"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/pmamm/v1"
	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/shares/v1"
)

func (m *market) touch(now int64) {
	if m.result != shares.Unresolved || now >= m.closes {
		return
	}
	liquidity := math.Max(MinLiquidity, pmamm.LiquidityAt(m.initialLiquidity, m.opens, now, m.closes))
	if liquidity >= m.pool.L {
		return
	}
	next, yes, no := pmamm.Rescale(m.pool, liquidity)
	m.pool = next
	m.ledger.Credit(m.creator, shares.Yes, yes)
	m.ledger.Credit(m.creator, shares.No, no)
	m.releasedYes += yes
	m.releasedNo += no
	m.checkConservation()
}

func Touch(cur realm, id uint64) {
	requireNoPayment(cur)
	get(id).touch(time.Now().Unix())
}

func (m *market) open(now int64) {
	if m.result != shares.Unresolved || now >= m.closes {
		panic("market closed")
	}
	if pmamm.LiquidityAt(m.initialLiquidity, m.opens, now, m.closes) < MinLiquidity {
		panic("trading liquidity below minimum")
	}
}

func Buy(cur realm, id uint64, side int, minShares int64) int64 {
	runtime.AssertOriginCall()
	budget := received(cur)
	buyer := cur.Previous().Address()
	m := get(id)
	now := time.Now().Unix()
	m.open(now)
	if minShares <= 0 || budget > pmamm.MaxAmount {
		panic("invalid trade limits")
	}
	if buyer != m.creator && !m.ledger.EverHeld(buyer) {
		reserved := m.ledger.HoldersCount()
		if !m.ledger.EverHeld(m.creator) {
			reserved++
		}
		if reserved >= MaxHolders {
			panic("market participant capacity reached")
		}
	}
	m.touch(now)
	tradeBudget := budget * 10_000 / (10_000 + FeeBps)
	if room := shares.MaxSets - m.ledger.Sets(); tradeBudget > room {
		tradeBudget = room
	}
	fill, cost, next := pmamm.BuyWithBudget(m.pool, side, tradeBudget)
	if fill < minShares {
		panic("buy slippage limit exceeded")
	}
	fee := ceilFee(cost)
	m.ledger.MintSets(cost)
	m.ledger.Credit(buyer, side, fill)
	m.pool = next
	m.checkConservation()
	m.recordTrade(now, cost, fee)
	send(cur, buyer, budget-cost-fee)
	return fill
}

func Sell(cur realm, id uint64, side int, amount, minOut int64) int64 {
	requireNoPayment(cur)
	m := get(id)
	now := time.Now().Unix()
	m.open(now)
	if minOut <= 0 {
		panic("invalid sale minimum")
	}
	m.touch(now)
	out, next := pmamm.QuoteSell(m.pool, side, amount)
	fee := ceilFee(out)
	if out-fee < minOut {
		panic("sell slippage limit exceeded")
	}
	trader := cur.Previous().Address()
	m.ledger.Debit(trader, side, amount)
	m.ledger.BurnSets(out)
	m.pool = next
	m.checkConservation()
	m.recordTrade(now, out, fee)
	send(cur, trader, out-fee)
	return out - fee
}

func Merge(cur realm, id uint64, pairs int64) {
	requireNoPayment(cur)
	m := get(id)
	if pairs <= 0 || m.result != shares.Unresolved || time.Now().Unix() >= m.closes {
		panic("merge unavailable")
	}
	a := cur.Previous().Address()
	m.ledger.Debit(a, shares.Yes, pairs)
	m.ledger.Debit(a, shares.No, pairs)
	m.ledger.BurnSets(pairs)
	m.checkConservation()
	send(cur, a, pairs)
}

func WithdrawLP(cur realm, id uint64) {
	requireNoPayment(cur)
	m := get(id)
	a := cur.Previous().Address()
	if a != m.creator {
		panic("only the creator can withdraw fees")
	}
	m.touch(time.Now().Unix())
	amount := m.fees
	m.fees = 0
	send(cur, a, amount)
}

func ceilFee(amount int64) int64 { return (amount*FeeBps + 9999) / 10_000 }

func (m *market) recordTrade(now, collateral, fee int64) {
	m.fees += fee
	if collateral <= math.MaxInt64-m.volume {
		m.volume += collateral
	}
	if fee <= math.MaxInt64-m.earnedFees {
		m.earnedFees += fee
	}
	m.recordPrice(now)
}
