// Package vault is the share-vault invariant pack (FR-D-02). It registers
// proven invariants on a realm's Shield, given functions that read the
// realm's maintained totals:
//
//   - vault-solvency: the assets held cover every share at its high-water
//     price, so the share price never falls outside a declared fee event;
//   - vault-backing: the assets held cover the liabilities the realm books;
//   - an optional withdraw meter (amount per window).
//
// Prices are compared by cross-multiplication with overflow checks; an
// overflow panics and so reverts the call, never passes it.
package vault

import (
	"math/overflow"

	"gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody"
)

// Config tells the pack how to read the realm's state.
type Config struct {
	Assets      func() int64 // what the realm actually holds (banker balance)
	TotalShares func() int64 // shares outstanding
	Liabilities func() int64 // what the realm books as owed to holders; nil skips vault-backing

	WithdrawWindow int64 // blocks; 0 = no withdraw meter
	WithdrawLimit  int64 // max amount withdrawn per window
}

// Pack keeps the share-price high-water mark between calls.
type Pack struct {
	cfg       Config
	hwmAssets int64
	hwmShares int64
	feeEvent  bool

	// Withdraws is the withdraw meter, or nil. The realm calls
	// Withdraws.Add(amount) inside its withdraw paths.
	Withdraws *antibody.Meter
}

// Register adds the pack's invariants (and meter) to s. Call it from init.
func Register(s *antibody.Shield, cfg Config) *Pack {
	if cfg.Assets == nil || cfg.TotalShares == nil {
		panic("vault pack: Assets and TotalShares are required")
	}
	p := &Pack{cfg: cfg}
	s.Invariant("vault-solvency", p.solvent)
	if cfg.Liabilities != nil {
		s.Invariant("vault-backing", func() bool { return cfg.Assets() >= cfg.Liabilities() })
	}
	if cfg.WithdrawWindow > 0 {
		p.Withdraws = s.Meter("withdraw", cfg.WithdrawWindow, cfg.WithdrawLimit)
	}
	return p
}

// FeeEvent declares that the current call legitimately lowers the share
// price (a fee is taken); the high-water mark resets at its check.
func (p *Pack) FeeEvent() { p.feeEvent = true }

// HighWater returns the recorded high-water price as assets/shares.
func (p *Pack) HighWater() (assets, shares int64) { return p.hwmAssets, p.hwmShares }

func (p *Pack) solvent() bool {
	assets, shares := p.cfg.Assets(), p.cfg.TotalShares()
	if assets < 0 || shares < 0 {
		return false
	}
	if shares == 0 { // empty vault: no holders to protect, price undefined
		p.hwmAssets, p.hwmShares, p.feeEvent = 0, 0, false
		return true
	}
	if p.hwmShares == 0 || p.feeEvent {
		p.hwmAssets, p.hwmShares, p.feeEvent = assets, shares, false
		return true
	}
	// assets/shares >= hwmAssets/hwmShares  <=>  assets*hwmShares >= hwmAssets*shares
	lhs := overflow.Mulp(int(assets), int(p.hwmShares))
	rhs := overflow.Mulp(int(p.hwmAssets), int(shares))
	if lhs < rhs {
		return false
	}
	if lhs > rhs { // price rose (yield, rounding in the vault's favour)
		p.hwmAssets, p.hwmShares = assets, shares
	}
	return true
}
