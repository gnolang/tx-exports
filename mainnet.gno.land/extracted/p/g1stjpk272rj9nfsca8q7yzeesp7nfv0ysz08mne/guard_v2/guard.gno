package guard_v2

import (
	"chain/runtime"

	"gno.land/p/nt/ufmt/v0"
)

const (
	MaxPauseBlocks     int64 = 302400 // ~7 days at ~2s/block
	DefaultPauseBlocks int64 = 151200 // ~3.5 days default for admin SetPaused(true)
)

type Limits struct {
	MaxSinglePayout  int64 // 0 = no single-tx cap
	WindowSpendLimit int64 // 0 = no rolling window cap
	WindowBlocks     int64 // e.g. 43200 (~24h at 2s blocks)
	CooldownBlocks   int64 // minimum blocks between payouts
}

type Firewall struct {
	Limits           Limits
	GuardianAddr     address
	PausedUntilBlock int64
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

func (f *Firewall) IsPaused() bool {
	return runtime.ChainHeight() < f.PausedUntilBlock
}

// SetGuardian updates or clears (with "") the fast-response pause guardian.
func (f *Firewall) SetGuardian(guardian address) {
	f.GuardianAddr = guardian
}

// TriggerEmergencyPause lets GuardianAddr trigger a bounded pause without
// holding admin rights to change limits or lift the pause early.
func (f *Firewall) TriggerEmergencyPause(caller address, durationBlocks int64) int64 {
	if f.GuardianAddr == "" || caller != f.GuardianAddr {
		panic("unauthorized: guardian only")
	}
	if durationBlocks <= 0 || durationBlocks > MaxPauseBlocks {
		panic("pause duration must be between 1 and MaxPauseBlocks")
	}
	until := runtime.ChainHeight() + durationBlocks
	if until > f.PausedUntilBlock {
		f.PausedUntilBlock = until
	}
	return f.PausedUntilBlock
}

// SetPaused sets a bounded default pause when true, or lifts an active pause when false.
func (f *Firewall) SetPaused(paused bool) {
	if paused {
		until := runtime.ChainHeight() + DefaultPauseBlocks
		if until > f.PausedUntilBlock {
			f.PausedUntilBlock = until
		}
		return
	}
	f.PausedUntilBlock = 0
}

func (f *Firewall) UpdateLimits(lim Limits) {
	if lim.MaxSinglePayout < 0 || lim.WindowSpendLimit < 0 || lim.WindowBlocks < 0 || lim.CooldownBlocks < 0 {
		panic("guard limits cannot be negative")
	}
	f.Limits = lim
}

// CheckAndRecord enforces all treasury guardrails and records the spend atomically.
func (f *Firewall) CheckAndRecord(amount int64) {
	if f.IsPaused() {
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
		`{"paused":%v,"paused_until_block":%d,"guardian":%q,"max_single_payout":%d,"window_spend_limit":%d,"window_blocks":%d,"cooldown_blocks":%d,"window_start_block":%d,"window_spent":%d,"total_spent":%d,"payout_count":%d}`,
		f.IsPaused(), f.PausedUntilBlock, f.GuardianAddr.String(),
		f.Limits.MaxSinglePayout, f.Limits.WindowSpendLimit, f.Limits.WindowBlocks,
		f.Limits.CooldownBlocks, f.WindowStartBlock, f.WindowSpent, f.TotalSpent, f.PayoutCount,
	)
}
