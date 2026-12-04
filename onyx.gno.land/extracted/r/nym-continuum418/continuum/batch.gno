package continuum

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"

	"gno.land/p/aeddi/panictoerr/v0"
	"gno.land/p/nym-continuum418/laws"
	"gno.land/p/nym-continuum418/walras"
)

var (
	ErrIntentNotFound = errors.New("continuum: intent not found")
	ErrInsufficientTx = errors.New("continuum: insufficient ugnot attached for buy intent")
)

// Intent is a trader's batch limit order escrowed until ClearBatch settles all orders at uniform p*.
type Intent struct {
	ID          uint64
	MarketID    uint64
	Owner       address
	IsBuy       bool
	AmountBase  int64
	LimitPrice  int64 // Max price for buys, Min price for sells (scaled by walras.PriceScale)
	QuoteEscrow int64 // Escrowed quote units (buys)
	BaseEscrow  int64 // Escrowed GRC20 base units (sells)
}

func isWorseBuy(cand, curWorst *Intent) bool {
	if cand.LimitPrice != curWorst.LimitPrice {
		return cand.LimitPrice < curWorst.LimitPrice
	}
	if cand.QuoteEscrow != curWorst.QuoteEscrow {
		return cand.QuoteEscrow < curWorst.QuoteEscrow
	}
	return cand.ID < curWorst.ID
}

func isWorseSell(cand, curWorst *Intent) bool {
	if cand.LimitPrice != curWorst.LimitPrice {
		return cand.LimitPrice > curWorst.LimitPrice
	}
	if cand.AmountBase != curWorst.AmountBase {
		return cand.AmountBase < curWorst.AmountBase
	}
	return cand.ID < curWorst.ID
}

func findWorstSideIndex(pending []*Intent, wantBuy bool) int {
	idx := -1
	for i, it := range pending {
		if it.IsBuy != wantBuy {
			continue
		}
		if idx == -1 {
			idx = i
			continue
		}
		if wantBuy {
			if isWorseBuy(it, pending[idx]) {
				idx = i
			}
		} else {
			if isWorseSell(it, pending[idx]) {
				idx = i
			}
		}
	}
	return idx
}

// tryEvictWorstIntent defeats 64-slot queue-stuffing DoS by evicting the least competitive resting
// order (or reclaiming cross-side parity when one side hogs > MaxPendingIntents/2 slots) and
// refunding 100% of its remaining escrow.
func tryEvictWorstIntent(cur realm, m *Market, incomingIsBuy bool, incomingLimitPrice int64) {
	buyCount := 0
	sellCount := 0
	for _, it := range m.PendingIntents {
		if it.IsBuy {
			buyCount++
		} else {
			sellCount++
		}
	}

	evictIdx := -1
	half := MaxPendingIntents / 2

	switch {
	case !incomingIsBuy && buyCount > half:
		// Anti-starvation parity rule: Buy side hogs > 32 slots -> evict worst resting Buy unconditionally.
		evictIdx = findWorstSideIndex(m.PendingIntents, true)
	case incomingIsBuy && sellCount > half:
		// Anti-starvation parity rule: Sell side hogs > 32 slots -> evict worst resting Sell unconditionally.
		evictIdx = findWorstSideIndex(m.PendingIntents, false)
	case incomingIsBuy:
		// Same-side price-priority rule: incoming Buy must strictly beat worst resting Buy LimitPrice.
		candIdx := findWorstSideIndex(m.PendingIntents, true)
		if candIdx != -1 && incomingLimitPrice > m.PendingIntents[candIdx].LimitPrice {
			evictIdx = candIdx
		}
	default:
		// Same-side price-priority rule: incoming Sell must strictly beat worst resting Sell LimitPrice.
		candIdx := findWorstSideIndex(m.PendingIntents, false)
		if candIdx != -1 && incomingLimitPrice < m.PendingIntents[candIdx].LimitPrice {
			evictIdx = candIdx
		}
	}

	if evictIdx == -1 {
		panic(ErrIntentCapReached)
	}

	worst := m.PendingIntents[evictIdx]
	m.PendingIntents = append(m.PendingIntents[:evictIdx], m.PendingIntents[evictIdx+1:]...)
	m.EvictedCount++

	if worst.IsBuy {
		if worst.QuoteEscrow > 0 {
			if m.QuoteToken == nil {
				totalIntentQuoteEscrow -= worst.QuoteEscrow
			}
			sendQuoteFromHub(m, cur, worst.Owner, worst.QuoteEscrow)
		}
	} else {
		if worst.BaseEscrow > 0 {
			if err := m.BaseToken.RealmTeller(0, cur).Transfer(0, cur, worst.Owner, worst.BaseEscrow); err != nil {
				panic(err)
			}
		}
	}

	chain.Emit("IntentEvicted",
		"market_id", strconv.FormatUint(m.ID, 10),
		"evicted_id", strconv.FormatUint(worst.ID, 10),
		"trader", worst.Owner.String(),
	)
}

// SubmitBuyIntent escrows native ugnot to buy up to amountBase at uniform clearing price <= maxPrice.
func SubmitBuyIntent(cur realm, marketID uint64, amountBase, maxPrice int64) uint64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}
	if m.QuoteToken != nil {
		panic(ErrGRC20QuoteMarket)
	}
	if amountBase <= 0 || maxPrice < m.PriceMin || maxPrice > m.PriceMax {
		panic(ErrInvalidParams)
	}
	sent := incomingUnassignedQuote(cur)
	if sent < MinIntentQuote {
		panic(ErrInvalidAmount)
	}
	reqQuote, ok2 := walras.MulDivUp(amountBase, maxPrice, walras.PriceScale)
	if !ok2 || sent < reqQuote {
		panic(ErrInsufficientTx)
	}
	enforceSessionGuard(caller, sent, cur.Address())

	if len(m.PendingIntents) >= MaxPendingIntents {
		tryEvictWorstIntent(cur, m, true, maxPrice)
	}

	id := uint64(nextIntentID.Next())
	intent := &Intent{
		ID:          id,
		MarketID:    marketID,
		Owner:       caller,
		IsBuy:       true,
		AmountBase:  amountBase,
		LimitPrice:  maxPrice,
		QuoteEscrow: sent,
	}
	m.PendingIntents = append(m.PendingIntents, intent)
	totalIntentQuoteEscrow += sent

	chain.Emit("BuyIntentSubmitted",
		"intent_id", strconv.FormatUint(id, 10),
		"market_id", strconv.FormatUint(marketID, 10),
		"owner", caller.String(),
		"base", strconv.FormatInt(amountBase, 10),
		"max_price", strconv.FormatInt(maxPrice, 10),
	)
	return id
}

// SubmitBuyIntentGRC20 pulls approved GRC20 quote tokens to buy up to amountBase at uniform clearing price <= maxPrice.
func SubmitBuyIntentGRC20(cur realm, marketID uint64, amountBase, maxPrice int64) uint64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}
	if m.QuoteToken == nil {
		panic(ErrNativeQuoteMarket)
	}
	if amountBase <= 0 || maxPrice < m.PriceMin || maxPrice > m.PriceMax {
		panic(ErrInvalidParams)
	}
	reqQuote, ok2 := walras.MulDivUp(amountBase, maxPrice, walras.PriceScale)
	if !ok2 || reqQuote < MinIntentQuote {
		panic(ErrInvalidAmount)
	}
	enforceSessionGuard(caller, reqQuote, cur.Address())

	if len(m.PendingIntents) >= MaxPendingIntents {
		tryEvictWorstIntent(cur, m, true, maxPrice)
	}

	if err := m.QuoteToken.RealmTeller(0, cur).TransferFrom(0, cur, caller, cur.Address(), reqQuote); err != nil {
		panic(err)
	}

	id := uint64(nextIntentID.Next())
	intent := &Intent{
		ID:          id,
		MarketID:    marketID,
		Owner:       caller,
		IsBuy:       true,
		AmountBase:  amountBase,
		LimitPrice:  maxPrice,
		QuoteEscrow: reqQuote,
	}
	m.PendingIntents = append(m.PendingIntents, intent)

	chain.Emit("BuyIntentSubmitted",
		"intent_id", strconv.FormatUint(id, 10),
		"market_id", strconv.FormatUint(marketID, 10),
		"owner", caller.String(),
		"base", strconv.FormatInt(amountBase, 10),
		"max_price", strconv.FormatInt(maxPrice, 10),
		"quote_denom", m.QuoteDenom,
	)
	return id
}

// SubmitSellIntent escrows GRC20 base tokens to sell up to amountBase at uniform clearing price >= minPrice.
func SubmitSellIntent(cur realm, marketID uint64, amountBase, minPrice int64) uint64 {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}
	if amountBase <= 0 || minPrice < m.PriceMin || minPrice > m.PriceMax {
		panic(ErrInvalidParams)
	}
	if amountBase < MinIntentBase {
		panic(ErrInvalidAmount)
	}
	enforceSessionGuard(caller, amountBase, cur.Address())

	if len(m.PendingIntents) >= MaxPendingIntents {
		tryEvictWorstIntent(cur, m, false, minPrice)
	}

	if err := m.BaseToken.RealmTeller(0, cur).TransferFrom(0, cur, caller, cur.Address(), amountBase); err != nil {
		panic(err)
	}

	id := uint64(nextIntentID.Next())
	intent := &Intent{
		ID:         id,
		MarketID:   marketID,
		Owner:      caller,
		IsBuy:      false,
		AmountBase: amountBase,
		LimitPrice: minPrice,
		BaseEscrow: amountBase,
	}
	m.PendingIntents = append(m.PendingIntents, intent)

	chain.Emit("SellIntentSubmitted",
		"intent_id", strconv.FormatUint(id, 10),
		"market_id", strconv.FormatUint(marketID, 10),
		"owner", caller.String(),
		"base", strconv.FormatInt(amountBase, 10),
		"min_price", strconv.FormatInt(minPrice, 10),
	)
	return id
}

// CancelIntent removes a pending intent and refunds its escrowed assets to the owner.
func CancelIntent(cur realm, marketID, intentID uint64) {
	if flashLocked {
		panic(ErrReentrancy)
	}
	caller := mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}

	idx := -1
	for i, it := range m.PendingIntents {
		if it.ID == intentID {
			idx = i
			break
		}
	}
	if idx == -1 {
		panic(ErrIntentNotFound)
	}
	it := m.PendingIntents[idx]
	if it.Owner != caller {
		panic(ErrUnauthorized)
	}

	// Remove from pending slice before external transfers (CEI).
	m.PendingIntents = append(m.PendingIntents[:idx], m.PendingIntents[idx+1:]...)
	if it.QuoteEscrow > 0 {
		if m.QuoteToken == nil {
			totalIntentQuoteEscrow -= it.QuoteEscrow
		}
		sendQuoteFromHub(m, cur, it.Owner, it.QuoteEscrow)
	}
	if it.BaseEscrow > 0 {
		if err := m.BaseToken.RealmTeller(0, cur).Transfer(0, cur, it.Owner, it.BaseEscrow); err != nil {
			panic(err)
		}
	}
}

// ClearBatch aggregates all active functional Vault laws and pending Trader Intents,
// computes the uniform Walrasian equilibrium price p*, and settles all sub-realm vaults
// and traders atomically with zero-dust conservation.
func ClearBatch(cur realm, marketID uint64) walras.Result {
	if flashLocked {
		panic(ErrReentrancy)
	}
	_ = mustCaller(0, cur)
	m, ok := markets[marketID]
	if !ok {
		panic(ErrMarketNotFound)
	}

	height := runtime.ChainHeight()
	var activeVaults []*Vault
	for _, vid := range m.VaultIDs {
		v := vaults[vid]
		if v != nil && v.Active && (v.BaseBal > 0 || v.QuoteBal > 0) {
			activeVaults = append(activeVaults, v)
		}
	}

	pending := m.PendingIntents
	participants := make([]walras.Participant, 0, len(activeVaults)+len(pending))

	// 1. Add live functional liquidity vaults (wrapped with PanicToError defense-in-depth).
	for _, v := range activeVaults {
		vault := v
		ctx := laws.MarketContext{
			BlockHeight:      height,
			LastPrice:        m.LastPrice,
			VaultBase:        vault.BaseBal,
			VaultQuote:       vault.QuoteBal,
			CumulativeFilled: vault.VolumeBase,
		}
		participants = append(participants, walras.Participant{
			ID:          "vault:" + strconv.FormatUint(vault.ID, 10),
			MaxBuy:      -1, // bounded dynamically by QuoteBudget
			MaxSell:     vault.BaseBal,
			QuoteBudget: vault.QuoteBal,
			Demand: func(p int64) int64 {
				var out int64
				if err := panictoerr.PanicToError(func() {
					out = vault.Law.Demand(p, ctx)
				}); err != nil {
					return 0
				}
				return out
			},
		})
	}

	// 2. Add pending trader CoW limit intents.
	for _, it := range pending {
		intent := it
		if intent.IsBuy {
			participants = append(participants, walras.Participant{
				ID:          "intent:" + strconv.FormatUint(intent.ID, 10),
				MaxBuy:      intent.AmountBase,
				MaxSell:     0,
				QuoteBudget: intent.QuoteEscrow,
				Demand: func(p int64) int64 {
					if p <= intent.LimitPrice {
						return intent.AmountBase
					}
					return 0
				},
			})
		} else {
			participants = append(participants, walras.Participant{
				ID:          "intent:" + strconv.FormatUint(intent.ID, 10),
				MaxBuy:      0,
				MaxSell:     intent.BaseEscrow,
				QuoteBudget: 0,
				Demand: func(p int64) int64 {
					if p >= intent.LimitPrice {
						return -intent.AmountBase
					}
					return 0
				},
			})
		}
	}

	res, err := walras.Solve(participants, m.PriceMin, m.PriceMax, m.FeeBps)
	if err != nil {
		panic(err)
	}
	if res.MatchedBase == 0 {
		return res
	}

	// Phase A (Hub Pull): Pull all sold base tokens and paid quote units from selling/buying vaults
	// into the hub address (cur.Address()), then Phase B (Hub Distribute) pays out all winners.
	// Because sum(BaseDelta)==0 and sum(QuoteDelta)+ProtocolFee==0, the hub settles with 0 dust.
	hubAddr := cur.Address()
	hubTeller := m.BaseToken.RealmTeller(0, cur)

	numVaults := len(activeVaults)

	// Phase A: Collect from vaults that sold base or spent quote.
	for i := 0; i < numVaults; i++ {
		v := activeVaults[i]
		f := res.Fills[i]
		if f.BaseDelta == 0 && f.QuoteDelta == 0 {
			continue
		}
		sub := vaultSubRealm(0, cur, v.ID)
		if f.BaseDelta < 0 {
			sold := -f.BaseDelta
			v.BaseBal -= sold
			if err := m.BaseToken.RealmTeller(0, sub).Transfer(0, sub, hubAddr, sold); err != nil {
				panic(err)
			}
		}
		if f.QuoteDelta < 0 {
			spent := -f.QuoteDelta
			v.QuoteBal -= spent
			sendQuoteFromSub(m, sub, v.SubAddr, hubAddr, spent)
		}
	}

	// Phase B: Credit vaults that bought base or earned quote.
	for i := 0; i < numVaults; i++ {
		v := activeVaults[i]
		f := res.Fills[i]
		if f.BaseDelta == 0 && f.QuoteDelta == 0 {
			continue
		}
		if f.BaseDelta > 0 {
			v.BaseBal += f.BaseDelta
			if err := hubTeller.Transfer(0, cur, v.SubAddr, f.BaseDelta); err != nil {
				panic(err)
			}
		}
		if f.QuoteDelta > 0 {
			v.QuoteBal += f.QuoteDelta
			sendQuoteFromHub(m, cur, v.SubAddr, f.QuoteDelta)
		}
		v.FillsCount++
		if f.BaseDelta > 0 {
			v.VolumeBase += f.BaseDelta
		} else {
			v.VolumeBase += -f.BaseDelta
		}
	}

	// Phase C: Settle trader intents (partial fills retain unfilled remainder in m.PendingIntents;
	// full fills refund any price-improvement quote surplus).
	var remaining []*Intent
	clearedIntents := 0
	for j, it := range pending {
		f := res.Fills[numVaults+j]
		if f.BaseDelta == 0 && f.QuoteDelta == 0 {
			remaining = append(remaining, it)
			continue
		}
		clearedIntents++
		if it.IsBuy {
			filled := f.BaseDelta
			spent := -f.QuoteDelta
			if filled > 0 {
				if err := hubTeller.Transfer(0, cur, it.Owner, filled); err != nil {
					panic(err)
				}
			}
			if filled > 0 && filled < it.AmountBase && it.QuoteEscrow > spent {
				// Partial fill: retain remaining order size and unspent quote escrow in queue.
				it.AmountBase -= filled
				it.QuoteEscrow -= spent
				if m.QuoteToken == nil {
					totalIntentQuoteEscrow -= spent
				}
				remaining = append(remaining, it)
			} else {
				refund := it.QuoteEscrow - spent
				if m.QuoteToken == nil {
					totalIntentQuoteEscrow -= it.QuoteEscrow
				}
				if refund > 0 {
					sendQuoteFromHub(m, cur, it.Owner, refund)
				}
			}
		} else {
			sold := -f.BaseDelta
			if f.QuoteDelta > 0 {
				sendQuoteFromHub(m, cur, it.Owner, f.QuoteDelta)
			}
			if sold > 0 && sold < it.AmountBase && it.BaseEscrow > sold {
				// Partial fill: retain remaining base size and escrow in queue.
				it.AmountBase -= sold
				it.BaseEscrow -= sold
				remaining = append(remaining, it)
			} else {
				refundBase := it.BaseEscrow - sold
				if refundBase > 0 {
					if err := hubTeller.Transfer(0, cur, it.Owner, refundBase); err != nil {
						panic(err)
					}
				}
			}
		}
	}
	m.PendingIntents = remaining

	// Update market telemetry & protocol fee ledger.
	m.LastPrice = res.ClearingPrice
	m.TotalVolumeBase += res.MatchedBase
	m.TotalVolumeQuote += res.GrossQuote
	m.TotalBatches++
	m.ProtocolFees += res.ProtocolFee
	if m.QuoteToken == nil {
		totalProtocolFees += res.ProtocolFee
	} else {
		m.ProtocolFeeBal += res.ProtocolFee
	}

	rec := BatchRecord{
		BatchNum:      m.TotalBatches,
		BlockHeight:   height,
		ClearingPrice: res.ClearingPrice,
		MatchedBase:   res.MatchedBase,
		GrossQuote:    res.GrossQuote,
		ProtocolFee:   res.ProtocolFee,
		ActiveVaults:  numVaults,
		ClearedOrders: clearedIntents,
	}
	m.History = append(m.History, rec)
	if len(m.History) > MaxHistoryEntries {
		m.History = m.History[len(m.History)-MaxHistoryEntries:]
	}

	chain.Emit("BatchCleared",
		"market_id", strconv.FormatUint(marketID, 10),
		"batch", strconv.FormatUint(m.TotalBatches, 10),
		"clearing_price", strconv.FormatInt(res.ClearingPrice, 10),
		"matched_base", strconv.FormatInt(res.MatchedBase, 10),
		"protocol_fee", strconv.FormatInt(res.ProtocolFee, 10),
	)
	return res
}

// GetIntentSnapshot returns value-copy telemetry for a pending intent in marketID.
func GetIntentSnapshot(marketID, intentID uint64) (owner address, isBuy bool, amountBase, limitPrice, quoteEscrow, baseEscrow int64, exists bool) {
	m, ok := markets[marketID]
	if !ok {
		return "", false, 0, 0, 0, 0, false
	}
	for _, it := range m.PendingIntents {
		if it.ID == intentID {
			return it.Owner, it.IsBuy, it.AmountBase, it.LimitPrice, it.QuoteEscrow, it.BaseEscrow, true
		}
	}
	return "", false, 0, 0, 0, 0, false
}

// PreviewEquilibrium computes the current Walrasian clearing price and matched volume
// without mutating state (callable via zero-gas vm/qeval!).
func PreviewEquilibrium(marketID uint64) (clearingPrice, matchedBase, excessDemand int64) {
	m, ok := markets[marketID]
	if !ok {
		return 0, 0, 0
	}
	height := runtime.ChainHeight()
	participants := make([]walras.Participant, 0, len(m.VaultIDs)+len(m.PendingIntents))

	for _, vid := range m.VaultIDs {
		v := vaults[vid]
		if v == nil || !v.Active || (v.BaseBal == 0 && v.QuoteBal == 0) {
			continue
		}
		vault := v
		ctx := laws.MarketContext{
			BlockHeight:      height,
			LastPrice:        m.LastPrice,
			VaultBase:        vault.BaseBal,
			VaultQuote:       vault.QuoteBal,
			CumulativeFilled: vault.VolumeBase,
		}
		participants = append(participants, walras.Participant{
			ID:          "vault:" + strconv.FormatUint(vault.ID, 10),
			MaxBuy:      -1,
			MaxSell:     vault.BaseBal,
			QuoteBudget: vault.QuoteBal,
			Demand: func(p int64) int64 {
				var out int64
				if err := panictoerr.PanicToError(func() {
					out = vault.Law.Demand(p, ctx)
				}); err != nil {
					return 0
				}
				return out
			},
		})
	}
	for _, it := range m.PendingIntents {
		intent := it
		if intent.IsBuy {
			participants = append(participants, walras.Participant{
				ID:          "intent:" + strconv.FormatUint(intent.ID, 10),
				MaxBuy:      intent.AmountBase,
				QuoteBudget: intent.QuoteEscrow,
				Demand: func(p int64) int64 {
					if p <= intent.LimitPrice {
						return intent.AmountBase
					}
					return 0
				},
			})
		} else {
			participants = append(participants, walras.Participant{
				ID:      "intent:" + strconv.FormatUint(intent.ID, 10),
				MaxSell: intent.BaseEscrow,
				Demand: func(p int64) int64 {
					if p >= intent.LimitPrice {
						return -intent.AmountBase
					}
					return 0
				},
			})
		}
	}

	res, err := walras.Solve(participants, m.PriceMin, m.PriceMax, m.FeeBps)
	if err != nil {
		return m.LastPrice, 0, 0
	}
	return res.ClearingPrice, res.MatchedBase, res.ExcessDemand
}
