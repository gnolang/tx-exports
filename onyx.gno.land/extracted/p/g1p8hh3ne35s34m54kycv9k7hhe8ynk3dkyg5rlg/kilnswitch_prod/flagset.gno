package kilnswitch_prod

import (
	"crypto/sha256"
	"encoding/binary"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// FlagConfig holds the settings for a single feature flag or circuit breaker.
type FlagConfig struct {
	Enabled    bool
	RolloutPct uint8  // 0 to 100
	Reason     string // Audit note explaining why it was toggled or paused
	UpdatedAt  int64  // Block height of last update
}

// FlagSet manages a collection of feature flags using a deterministic AVL tree.
type FlagSet struct {
	flags *avl.Tree // key: string -> value: FlagConfig
}

// NewFlagSet initializes an empty FlagSet.
func NewFlagSet() *FlagSet {
	return &FlagSet{
		flags: avl.NewTree(),
	}
}

// Set creates or updates a feature flag.
func (fs *FlagSet) Set(key string, enabled bool, rolloutPct uint8, reason string, height int64) {
	if key == "" {
		panic("kilnswitch: flag key cannot be empty")
	}
	if rolloutPct > 100 {
		panic("kilnswitch: rollout percentage cannot exceed 100")
	}

	cfg := FlagConfig{
		Enabled:    enabled,
		RolloutPct: rolloutPct,
		Reason:     reason,
		UpdatedAt:  height,
	}
	fs.flags.Set(key, cfg)
}

// Trip is an emergency circuit-breaker helper that immediately disables a flag (0% rollout).
func (fs *FlagSet) Trip(key string, reason string, height int64) {
	fs.Set(key, false, 0, reason, height)
}

// Get retrieves a FlagConfig and a boolean indicating whether it exists.
func (fs *FlagSet) Get(key string) (FlagConfig, bool) {
	val := fs.flags.Get(key)
	if val == nil {
		return FlagConfig{}, false
	}
	return val.(FlagConfig), true
}

// IsEnabled returns true if the flag exists, is enabled, and has RolloutPct > 0.
func (fs *FlagSet) IsEnabled(key string) bool {
	cfg, exists := fs.Get(key)
	if !exists || !cfg.Enabled || cfg.RolloutPct == 0 {
		return false
	}
	return true
}

// IsEnabledForAddress uses deterministic SHA-256 hashing so a given address
// consistently falls inside or outside a percentage rollout.
func (fs *FlagSet) IsEnabledForAddress(key string, addr address) bool {
	cfg, exists := fs.Get(key)
	if !exists || !cfg.Enabled || cfg.RolloutPct == 0 {
		return false
	}
	if cfg.RolloutPct >= 100 {
		return true
	}

	sum := sha256.Sum256([]byte(key + ":" + addr.String()))
	val := binary.BigEndian.Uint32(sum[:4])
	bucket := uint8(val % 100) // 0..99
	return bucket < cfg.RolloutPct
}

// RequireActive acts like Solidity's require(isActive, "...") modifier.
// It panics (reverts the transaction) if the circuit breaker is tripped or missing.
func (fs *FlagSet) RequireActive(key string) {
	cfg, exists := fs.Get(key)
	if !exists {
		panic(ufmt.Sprintf("kilnswitch: flag %q does not exist", key))
	}
	if !cfg.Enabled || cfg.RolloutPct == 0 {
		if cfg.Reason != "" {
			panic(ufmt.Sprintf("kilnswitch: %q is paused (%s)", key, cfg.Reason))
		}
		panic(ufmt.Sprintf("kilnswitch: %q is paused", key))
	}
}

// Count returns the total number of registered flags.
func (fs *FlagSet) Count() int {
	return fs.flags.Size()
}

// Iterate loops through all flags in alphabetical order.
func (fs *FlagSet) Iterate(fn func(key string, cfg FlagConfig) bool) {
	fs.flags.Iterate("", "", func(key string, value any) bool {
		return fn(key, value.(FlagConfig))
	})
}
