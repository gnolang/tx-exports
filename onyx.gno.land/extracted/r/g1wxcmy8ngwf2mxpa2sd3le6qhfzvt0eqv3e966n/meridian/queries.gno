package meridian

import (
	"errors"
	"strings"
)

// GetStats returns a snapshot of global Meridian protocol telemetry for vm/qeval_json.
func GetStats() ProtocolStats {
	var openCount uint64
	markets.Iterate("", "", func(_ string, v any) bool {
		m := v.(*Market)
		if m.Status == StatusOpen {
			openCount++
		}
		return false
	})
	return ProtocolStats{
		MarketCount:          uint64(markets.Size()),
		OpenMarketCount:      openCount,
		TotalVolumeUgnot:     totalVolumeUgnot,
		TotalCollateralUgnot: totalCollateralUgnot,
		TotalTrades:          totalTrades,
		Arbiter:              arbiter.String(),
		FeeBps:               DefaultFeeBps,
		ResolutionBondUgnot:  DefaultResolutionBond,
	}
}

// GetMarkets returns a paginated slice of MarketView summaries (newest first).
func GetMarkets(offset, limit int) []MarketView {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	out := make([]MarketView, 0)
	markets.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		m := v.(*Market)
		spark := make([]int64, len(m.History))
		for i, pt := range m.History {
			spark[i] = pt.YesProbBps
		}
		out = append(out, MarketView{
			ID:                 m.ID,
			Creator:            m.Creator.String(),
			Question:           m.Question,
			Category:           m.Category,
			Status:             m.Status,
			YesProbBps:         m.Pool.ProbYesBps(),
			YesReserve:         m.Pool.YesReserve,
			NoReserve:          m.Pool.NoReserve,
			CollateralUgnot:    m.CollateralUgnot,
			VolumeUgnot:        m.VolumeUgnot,
			TradeCount:         m.TradeCount,
			CreatedAt:          m.CreatedAt,
			CloseTime:          m.CloseTime,
			ChallengeWindowSec: m.ChallengeWindowSec,
			ProposedYes:        m.ProposedYes,
			ProposedAt:         m.ProposedAt,
			SparklineBps:       spark,
		})
		return false
	})
	return out
}

// GetMarket returns a freshly copied MarketDetailView for vm/qeval_json.
func GetMarket(marketID uint64) (MarketDetailView, error) {
	m := getMarket(marketID)
	if m == nil {
		return MarketDetailView{}, errors.New("meridian: market not found")
	}
	hist := make([]PricePoint, len(m.History))
	copy(hist, m.History)
	return MarketDetailView{
		ID:                   m.ID,
		Creator:              m.Creator.String(),
		Question:             m.Question,
		Category:             m.Category,
		Criteria:             m.Criteria,
		Status:               m.Status,
		YesProbBps:           m.Pool.ProbYesBps(),
		YesReserve:           m.Pool.YesReserve,
		NoReserve:            m.Pool.NoReserve,
		FeeBps:               m.Pool.FeeBps,
		CollateralUgnot:      m.CollateralUgnot,
		FeesAccrued:          m.FeesAccrued,
		VolumeUgnot:          m.VolumeUgnot,
		TradeCount:           m.TradeCount,
		LiquidityWithdrawn:   m.LiquidityWithdrawn,
		CreatedAt:            m.CreatedAt,
		CloseTime:            m.CloseTime,
		ChallengeWindowSec:   m.ChallengeWindowSec,
		ResolutionBond:       m.ResolutionBond,
		Proposer:             m.Proposer.String(),
		ProposedYes:          m.ProposedYes,
		ProposedAt:           m.ProposedAt,
		EvidenceURL:          m.EvidenceURL,
		Challenger:           m.Challenger.String(),
		ChallengeEvidenceURL: m.ChallengeEvidenceURL,
		History:              hist,
	}, nil
}

// GetPosition returns one user's share balances in a specific market.
func GetPosition(marketID uint64, addr string) PositionView {
	a := address(addr)
	pos := getPosition(marketID, a)
	if pos == nil {
		return PositionView{MarketID: marketID, Address: addr}
	}
	return PositionView{
		MarketID:  marketID,
		Address:   addr,
		YesShares: pos.YesShares,
		NoShares:  pos.NoShares,
		Claimed:   pos.Claimed,
	}
}

// GetUserPortfolio returns all markets where addr holds shares or created liquidity.
func GetUserPortfolio(addr string) []PortfolioEntry {
	out := make([]PortfolioEntry, 0)
	a := address(addr)
	prefix := userMarketPrefix(a)
	end := prefix + "\xff"

	userMarkets.Iterate(prefix, end, func(k string, v any) bool {
		if !strings.HasPrefix(k, prefix) {
			return true
		}
		id := v.(uint64)
		m := getMarket(id)
		if m == nil {
			return false
		}
		pos := getPosition(id, a)
		var yesS, noS int64
		var claimed bool
		if pos != nil {
			yesS = pos.YesShares
			noS = pos.NoShares
			claimed = pos.Claimed
		}
		var claimable int64
		if !claimed {
			if m.Status == StatusResolvedYes {
				claimable = yesS
			} else if m.Status == StatusResolvedNo {
				claimable = noS
			}
		}
		isCreator := m.Creator == a
		canWithdraw := isCreator && isResolved(m.Status) && !m.LiquidityWithdrawn
		var lpVal int64
		if isCreator && !m.LiquidityWithdrawn {
			if isResolved(m.Status) {
				lpVal = winningSharesInPool(m) + m.FeesAccrued
			} else {
				lpVal = m.CollateralUgnot + m.FeesAccrued
			}
		}
		out = append(out, PortfolioEntry{
			MarketID:        m.ID,
			Question:        m.Question,
			Category:        m.Category,
			Status:          m.Status,
			YesProbBps:      m.Pool.ProbYesBps(),
			YesShares:       yesS,
			NoShares:        noS,
			Claimed:         claimed,
			ClaimableUgnot:  claimable,
			IsCreator:       isCreator,
			CanWithdrawLP:   canWithdraw,
			EstLPValueUgnot: lpVal,
		})
		return false
	})
	return out
}

// QuoteBuy returns an exact buy simulation for amountUgnot without mutating state.
func QuoteBuy(marketID uint64, buyYes bool, amountUgnot int64) (QuoteView, error) {
	m := getMarket(marketID)
	if m == nil {
		return QuoteView{}, errors.New("meridian: market not found")
	}
	oldProb := m.Pool.ProbYesBps()
	sharesOut, fee, newProb, err := m.Pool.QuoteBuy(buyYes, amountUgnot)
	if err != nil {
		return QuoteView{}, err
	}
	return QuoteView{
		OutputAmount:  sharesOut,
		FeeUgnot:      fee,
		NewYesProbBps: newProb,
		OldYesProbBps: oldProb,
	}, nil
}

// QuoteSell returns an exact sell simulation for sharesIn without mutating state.
func QuoteSell(marketID uint64, sellYes bool, sharesIn int64) (QuoteView, error) {
	m := getMarket(marketID)
	if m == nil {
		return QuoteView{}, errors.New("meridian: market not found")
	}
	oldProb := m.Pool.ProbYesBps()
	payout, fee, newProb, err := m.Pool.QuoteSell(sellYes, sharesIn)
	if err != nil {
		return QuoteView{}, err
	}
	return QuoteView{
		OutputAmount:  payout,
		FeeUgnot:      fee,
		NewYesProbBps: newProb,
		OldYesProbBps: oldProb,
	}, nil
}
