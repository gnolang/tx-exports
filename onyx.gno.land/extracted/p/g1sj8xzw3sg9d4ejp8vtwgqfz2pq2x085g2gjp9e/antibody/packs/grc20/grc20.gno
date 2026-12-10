// Package grc20 is the token invariant pack (FR-D-01):
//
//   - grc20-supply-sum: total supply equals the realm's tracked sum of
//     balances;
//   - grc20-supply-paths: supply changes only through the mint and burn
//     paths, which the realm reports with Mint and Burn;
//   - grc20-no-negative: no balance is negative.
package grc20

import "gno.land/p/g1sj8xzw3sg9d4ejp8vtwgqfz2pq2x085g2gjp9e/antibody"

// Config tells the pack how to read the token's state.
type Config struct {
	TotalSupply func() int64
	SumBalances func() int64 // maintained by the realm on every balance write
	AnyNegative func() bool  // nil skips grc20-no-negative
}

// Pack tracks supply changes made through the declared paths.
type Pack struct {
	cfg      Config
	expected int64
}

// Register adds the pack's invariants to s. The supply at registration is
// the baseline. Call it from init.
func Register(s *antibody.Shield, cfg Config) *Pack {
	if cfg.TotalSupply == nil || cfg.SumBalances == nil {
		panic("grc20 pack: TotalSupply and SumBalances are required")
	}
	p := &Pack{cfg: cfg, expected: cfg.TotalSupply()}
	s.Invariant("grc20-supply-sum", func() bool { return cfg.TotalSupply() == cfg.SumBalances() })
	s.Invariant("grc20-supply-paths", func() bool { return cfg.TotalSupply() == p.expected })
	if cfg.AnyNegative != nil {
		s.Invariant("grc20-no-negative", func() bool { return !cfg.AnyNegative() })
	}
	return p
}

// Mint records a legitimate supply increase; call it in the mint path.
func (p *Pack) Mint(n int64) { p.expected += n }

// Burn records a legitimate supply decrease; call it in the burn path.
func (p *Pack) Burn(n int64) { p.expected -= n }
