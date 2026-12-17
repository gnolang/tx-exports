package guard

import (
	"chain/runtime"

	"gno.land/p/nt/ufmt/v0"
)

type Limits struct {
	MaxSinglePayout  int64 // 0 = no single-tx cap
	WindowSpendLimit int64 // 0 = no rolling window cap
	WindowBlocks     int64 // e.g. 17280 (~24h at 5s blocks)
	CooldownBlocks   int64 // minimum blocks between payouts
}

type Firewall struct {
	Limits           Limits
	Paused           bool
	WindowStartBlock int64
	WindowSpent      int64
	LastPayoutBlock  int64
	TotalSpent       int64
	PayoutCount      uint64
}

func NewFirewall(lim Limits) *Firewall {
	return &Firewall{
		Limits:           lim,
		WindowStartBlock: runtime.ChainHeight(),
	}
}

func (f *Firewall) SetPaused(paused bool) {
	f.Paused = paused
}

func (f *Firewall) UpdateLimits(lim Limits) {
	if lim.MaxSinglePayout < 0 || lim.WindowSpendLimit < 0 || lim.WindowBlocks < 0 || lim.CooldownBlocks < 0 {
		panic("guard limits cannot be negative")
	}
	f.Limits = lim
}

// CheckAndRecord enforces all treasury guardrails and records the spend atomically.
func (f *Firewall) CheckAndRecord(amount int64) {
	if f.Paused {
		panic("treasury firewall is paused")
	}
	if amount <= 0 {
		panic("payout amount must be positive")
	}
	if f.Limits.MaxSinglePayout > 0 && amount > f.Limits.MaxSinglePayout {
		panic("exceeds max single payout limit")
	}

	now := runtime.ChainHeight()
	if f.PayoutCount > 0 && f.Limits.CooldownBlocks > 0 {
		if now-f.LastPayoutBlock < f.Limits.CooldownBlocks {
			panic("treasury cooldown active")
		}
	}

	if f.Limits.WindowBlocks > 0 && now-f.WindowStartBlock >= f.Limits.WindowBlocks {
		f.WindowStartBlock = now
		f.WindowSpent = 0
	}

	if f.Limits.WindowSpendLimit > 0 && f.WindowSpent+amount > f.Limits.WindowSpendLimit {
		panic("exceeds rolling window spend limit")
	}

	f.WindowSpent += amount
	f.TotalSpent += amount
	f.LastPayoutBlock = now
	f.PayoutCount++
}

func (f *Firewall) RenderJSON() string {
	return ufmt.Sprintf(
		`{"paused":%v,"max_single_payout":%d,"window_spend_limit":%d,"window_blocks":%d,"cooldown_blocks":%d,"window_start_block":%d,"window_spent":%d,"total_spent":%d,"payout_count":%d}`,
		f.Paused, f.Limits.MaxSinglePayout, f.Limits.WindowSpendLimit, f.Limits.WindowBlocks,
		f.Limits.CooldownBlocks, f.WindowStartBlock, f.WindowSpent, f.TotalSpent, f.PayoutCount,
	)
}
