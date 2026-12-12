// Package kittypolicy holds the spending rules for an AI agent's purse.
//
// It is pure: no state, no coins, no realm calls. A realm stores a Policy and
// a Window per purse, and asks Check before every payout. Any realm can import
// it to put an agent on the same leash.
package kittypolicy

import (
	"errors"
	"strings"
)

// Reason codes returned by Check, in the order the rules are evaluated.
// An empty string means the spend is allowed.
const (
	OK              = ""
	Expired         = "expired"
	NotAllowlisted  = "not_allowlisted"
	BadAmount       = "bad_amount"
	OverSpendCap    = "over_spend_cap"
	OverWindowCap   = "over_window_cap"
	MaxAllowlist    = 32
	MaxWindowBlocks = 30 * 24 * 1020 // ~30 days at ~3.5 s blocks
)

// Policy is what an owner allows an agent to do. Amounts are in ugnot,
// windows and expiry in block heights.
type Policy struct {
	PerSpendCap  int64    // max ugnot for one payout
	WindowCap    int64    // max ugnot across one window
	WindowBlocks int64    // window length in blocks
	ExpiryHeight int64    // 0 = never expires
	Allowlist    []string // recipient addresses; empty = nobody
}

// Window tracks spending inside the current window.
type Window struct {
	StartHeight int64
	Spent       int64
}

var (
	ErrCaps       = errors.New("kittypolicy: caps must be positive and per-spend cap <= window cap")
	ErrWindow     = errors.New("kittypolicy: window must be between 1 block and ~30 days")
	ErrAllowlist  = errors.New("kittypolicy: allowlist needs 1 to 32 valid, distinct addresses")
	ErrExpiryPast = errors.New("kittypolicy: expiry height must be 0 or in the future")
)

// Validate checks a policy before it is stored. height is the current block.
func Validate(p Policy, height int64) error {
	if p.PerSpendCap <= 0 || p.WindowCap <= 0 || p.PerSpendCap > p.WindowCap {
		return ErrCaps
	}
	if p.WindowBlocks <= 0 || p.WindowBlocks > MaxWindowBlocks {
		return ErrWindow
	}
	if p.ExpiryHeight != 0 && p.ExpiryHeight <= height {
		return ErrExpiryPast
	}
	if len(p.Allowlist) == 0 || len(p.Allowlist) > MaxAllowlist {
		return ErrAllowlist
	}
	seen := map[string]bool{}
	for _, a := range p.Allowlist {
		if !address(a).IsValid() || seen[a] {
			return ErrAllowlist
		}
		seen[a] = true
	}
	return nil
}

// ParseAllowlist splits a comma-separated list, trimming spaces and empties.
func ParseAllowlist(csv string) []string {
	out := []string{}
	for _, part := range strings.Split(csv, ",") {
		if s := strings.TrimSpace(part); s != "" {
			out = append(out, s)
		}
	}
	return out
}

// Roll returns the window to use at height: the same one while it is open,
// a fresh one once WindowBlocks have passed since it started.
// It is a fixed window, not a sliding one: up to 2x WindowCap can be spent
// across a window boundary.
func Roll(p Policy, w Window, height int64) Window {
	if w.StartHeight == 0 || height >= w.StartHeight+p.WindowBlocks {
		return Window{StartHeight: height}
	}
	return w
}

// Check returns OK if a payout of amount to `to` fits the policy at height,
// given a window already rolled for that height. Otherwise it returns the
// first rule that fails.
func Check(p Policy, w Window, height int64, to string, amount int64) string {
	if p.ExpiryHeight != 0 && height >= p.ExpiryHeight {
		return Expired
	}
	if !Allowed(p, to) {
		return NotAllowlisted
	}
	if amount <= 0 {
		return BadAmount
	}
	if amount > p.PerSpendCap {
		return OverSpendCap
	}
	// amount <= PerSpendCap <= WindowCap, so this sum cannot overflow while
	// Spent <= WindowCap, which Check itself guarantees.
	if w.Spent+amount > p.WindowCap {
		return OverWindowCap
	}
	return OK
}

// Allowed reports whether `to` is on the allowlist.
func Allowed(p Policy, to string) bool {
	for _, a := range p.Allowlist {
		if a == to {
			return true
		}
	}
	return false
}

// Remaining is what can still be spent in the window at height.
func Remaining(p Policy, w Window, height int64) int64 {
	w = Roll(p, w, height)
	if r := p.WindowCap - w.Spent; r > 0 {
		return r
	}
	return 0
}

// ResetsAt is the first block of the next window (0 if no window is open).
func ResetsAt(p Policy, w Window) int64 {
	if w.StartHeight == 0 {
		return 0
	}
	return w.StartHeight + p.WindowBlocks
}
