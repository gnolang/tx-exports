package gena

import (
	"time"

	"gno.land/p/gnoswap/gnsmath/v1"
	u256 "gno.land/p/gnoswap/uint256/v1"
)

// Reads for agents and the frontend. They return copies, never live state.

// VaultIDs lists up to limit deposited positions, starting at offset.
func VaultIDs(offset, limit int) []uint64 {
	ids := []uint64{}
	vaults.IterateByOffset(offset, limit, func(_ string, x any) bool {
		ids = append(ids, x.(*Vault).ID)
		return false
	})
	return ids
}

func GetVault(id uint64) Vault {
	v := *mustVault(id)
	v.live, v.history = nil, nil
	return v
}

// Snapshot is everything about a vault at one moment.
type Snapshot struct {
	Vault      Vault
	Tick       int32 // pool price now
	Liquidity  string
	Value      int64 // of the position without fees, in the quote token
	BondNeeded int64
	Scoring    bool
	Live       Move // set while scoring, with Managed and Alone as they stand
	History    []Move
}

// View reads a vault in one query.
func View(id uint64) Snapshot {
	v := mustVault(id)
	s := Snapshot{Vault: GetVault(id), Tick: spotTick(v.PoolKey), Liquidity: liquidityOf(id), History: GetHistory(id)}
	s.Value = worth(v)
	s.BondNeeded = BondNeeded(id)
	if s.Live, s.Scoring = GetLive(id); s.Scoring {
		s.Live.Managed, s.Live.Alone = LiveScore(id)
	}
	return s
}

// GetLive returns the move being scored, if there is one.
func GetLive(id uint64) (Move, bool) {
	if m := mustVault(id).live; m != nil {
		return *m, true
	}
	return Move{}, false
}

// GetHistory returns settled moves, oldest first.
func GetHistory(id uint64) []Move {
	out := []Move{}
	for _, m := range mustVault(id).history {
		out = append(out, *m)
	}
	return out
}

// LiveScore values the move being scored, in the quote token, at the last
// minute's average price. Once its period is over, it uses the price the
// settlement will use.
func LiveScore(id uint64) (managed, alone int64) {
	v := mustVault(id)
	if v.live == nil {
		panic("no move is being scored")
	}
	if time.Now().Unix() >= v.live.EndsAt {
		return score(v, endTick(v))
	}
	return score(v, recentTick(v.PoolKey))
}

func GetRecord(agent address) Record {
	if r, ok := records.Get(agent.String()).(*Record); ok {
		return *r
	}
	return Record{Agent: agent}
}

// Agents lists track records.
func Agents(offset, limit int) []Record {
	out := []Record{}
	records.IterateByOffset(offset, limit, func(_ string, x any) bool {
		out = append(out, *x.(*Record))
		return false
	})
	return out
}

// GetBond returns an agent's free and locked stake in a token.
func GetBond(agent address, token string) (free, locked int64) {
	if b, ok := bonds.Get(bondKey(agent, token)).(*Bond); ok {
		return b.Free, b.Locked
	}
	return 0, 0
}

// BondNeeded is what a move on this vault would lock right now.
func BondNeeded(id uint64) int64 {
	v := mustVault(id)
	return muldiv(u256.NewUintFromInt64(worth(v)), v.Rules.BondBps, 10000) + 1
}

func worth(v *Vault) int64 {
	sqrt := gnsmath.TickMathGetSqrtRatioAtTick(recentTick(v.PoolKey))
	p0, p1 := principal(liquidityOf(v.ID), v.Lower, v.Upper, sqrt)
	return toInt64(value(v.Rules.QuoteIs0, sqrt, p0, p1))
}
