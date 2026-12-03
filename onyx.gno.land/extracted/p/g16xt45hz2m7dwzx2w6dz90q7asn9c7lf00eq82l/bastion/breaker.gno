package bastion

import (
	"chain"
	"strconv"
	"time"
)

// PauseState records why and by whom a global or scoped circuit breaker was tripped.
type PauseState struct {
	Paused   bool
	Scope    string
	Reason   string
	By       address
	PausedAt int64 // unix seconds
}

// RateLimit tracks a fixed-window velocity cap for an action scope
// (e.g., max ugnot withdrawn per hour, or max mints per day).
type RateLimit struct {
	Scope       string
	MaxAmount   int64
	WindowSec   int64
	WindowStart int64
	Consumed    int64
	AutoPause   bool // if true, exceeding the limit automatically pauses `Scope`
}

// Remaining returns how much capacity remains in the current window at nowUnix.
func (rl *RateLimit) Remaining(nowUnix int64) int64 {
	if rl == nil {
		return 0
	}
	if nowUnix-rl.WindowStart >= rl.WindowSec {
		return rl.MaxAmount
	}
	rem := rl.MaxAmount - rl.Consumed
	if rem < 0 {
		return 0
	}
	return rem
}

// isGuardianOrAdmin checks if cf holds RoleGuardian or RoleAdmin (and passes policy).
func (g *Guard) isGuardianOrAdmin(cf callerFrame) error {
	if err := g.checkRoleFrame(cf, RoleGuardian); err == nil {
		return nil
	}
	return g.checkRoleFrame(cf, RoleAdmin)
}

// Pause trips the global circuit breaker. Callable by RoleGuardian or RoleAdmin.
func (g *Guard) Pause(_ int, rlm realm, reason string) error {
	if g == nil {
		return ErrNilGuard
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.isGuardianOrAdmin(cf); err != nil {
		return err
	}
	g.globalPause = PauseState{
		Paused:   true,
		Scope:    "GLOBAL",
		Reason:   reason,
		By:       cf.addr,
		PausedAt: time.Now().Unix(),
	}
	chain.Emit(
		EventPaused,
		"scope", "GLOBAL",
		"reason", reason,
		"by", cf.addr.String(),
	)
	return nil
}

// Unpause lifts the global circuit breaker. Strictly requires RoleAdmin.
func (g *Guard) Unpause(_ int, rlm realm) error {
	if g == nil {
		return ErrNilGuard
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.checkRoleFrame(cf, RoleAdmin); err != nil {
		return err
	}
	g.globalPause = PauseState{Scope: "GLOBAL"}
	chain.Emit(
		EventUnpaused,
		"scope", "GLOBAL",
		"by", cf.addr.String(),
	)
	return nil
}

// PauseScope trips the circuit breaker for a specific action scope (e.g. "withdraw").
// Callable by RoleGuardian or RoleAdmin.
func (g *Guard) PauseScope(_ int, rlm realm, scope, reason string) error {
	if g == nil {
		return ErrNilGuard
	}
	if scope == "" {
		return ErrInvalidScope
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.isGuardianOrAdmin(cf); err != nil {
		return err
	}
	st := &PauseState{
		Paused:   true,
		Scope:    scope,
		Reason:   reason,
		By:       cf.addr,
		PausedAt: time.Now().Unix(),
	}
	g.scopePauses.Set(scope, st)
	chain.Emit(
		EventPaused,
		"scope", scope,
		"reason", reason,
		"by", cf.addr.String(),
	)
	return nil
}

// UnpauseScope lifts the circuit breaker for a specific action scope. Requires RoleAdmin.
func (g *Guard) UnpauseScope(_ int, rlm realm, scope string) error {
	if g == nil {
		return ErrNilGuard
	}
	if scope == "" {
		return ErrInvalidScope
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.checkRoleFrame(cf, RoleAdmin); err != nil {
		return err
	}
	g.scopePauses.Remove(scope)
	chain.Emit(
		EventUnpaused,
		"scope", scope,
		"by", cf.addr.String(),
	)
	return nil
}

// IsPaused reports whether the global circuit breaker is active.
func (g *Guard) IsPaused() bool {
	if g == nil {
		return false
	}
	return g.globalPause.Paused
}

// GlobalPauseState returns the full PauseState for the global circuit breaker.
func (g *Guard) GlobalPauseState() PauseState {
	if g == nil {
		return PauseState{}
	}
	return g.globalPause
}

// IsScopePaused reports whether either the global breaker or `scope` is paused.
func (g *Guard) IsScopePaused(scope string) bool {
	if g == nil {
		return false
	}
	if g.globalPause.Paused {
		return true
	}
	if scope == "" {
		return false
	}
	if v := g.scopePauses.Get(scope); v != nil {
		return v.(*PauseState).Paused
	}
	return false
}

// CheckNotPaused returns ErrPaused if globally paused, or ErrScopePaused if `scope` is paused.
func (g *Guard) CheckNotPaused(scope string) error {
	if g == nil {
		return ErrNilGuard
	}
	if g.globalPause.Paused {
		return ErrPaused
	}
	if scope != "" {
		if v := g.scopePauses.Get(scope); v != nil && v.(*PauseState).Paused {
			return ErrScopePaused
		}
	}
	return nil
}

// AssertNotPaused panics if the global breaker or `scope` is paused.
func (g *Guard) AssertNotPaused(scope string) {
	if err := g.CheckNotPaused(scope); err != nil {
		panic(err)
	}
}

// ListPausedScopes returns all currently paused action scopes.
func (g *Guard) ListPausedScopes() []*PauseState {
	if g == nil {
		return nil
	}
	out := make([]*PauseState, 0, g.scopePauses.Size())
	g.scopePauses.Iterate("", "", func(_ string, v any) bool {
		ps := v.(*PauseState)
		if ps.Paused {
			out = append(out, ps)
		}
		return false
	})
	return out
}

// SetRateLimit configures a velocity cap for `scope`. Requires RoleAdmin.
func (g *Guard) SetRateLimit(_ int, rlm realm, scope string, maxAmount, windowSec int64, autoPause bool) error {
	if g == nil {
		return ErrNilGuard
	}
	if scope == "" {
		return ErrInvalidScope
	}
	if maxAmount <= 0 || windowSec <= 0 {
		return ErrInvalidRateLimit
	}
	cf, err := verifyCaller(0, rlm)
	if err != nil {
		return err
	}
	if err := g.checkRoleFrame(cf, RoleAdmin); err != nil {
		return err
	}
	rl := &RateLimit{
		Scope:       scope,
		MaxAmount:   maxAmount,
		WindowSec:   windowSec,
		WindowStart: time.Now().Unix(),
		Consumed:    0,
		AutoPause:   autoPause,
	}
	g.rateLimits.Set(scope, rl)
	chain.Emit(
		EventRateLimitConfigured,
		"scope", scope,
		"max_amount", strconv.FormatInt(maxAmount, 10),
		"window_sec", strconv.FormatInt(windowSec, 10),
		"auto_pause", strconv.FormatBool(autoPause),
		"by", cf.addr.String(),
	)
	return nil
}

// GetRateLimit returns the RateLimit configured for `scope`, if any.
func (g *Guard) GetRateLimit(scope string) (*RateLimit, bool) {
	if g == nil || scope == "" {
		return nil, false
	}
	if v := g.rateLimits.Get(scope); v != nil {
		return v.(*RateLimit), true
	}
	return nil, false
}

// ListRateLimits returns all configured rate limits in deterministic order.
func (g *Guard) ListRateLimits() []*RateLimit {
	if g == nil {
		return nil
	}
	out := make([]*RateLimit, 0, g.rateLimits.Size())
	g.rateLimits.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*RateLimit))
		return false
	})
	return out
}

// CheckAndConsume verifies that `scope` is not paused and consumes `amount`
// from its velocity window. If the limit is exceeded and AutoPause is enabled,
// the scope circuit breaker is tripped automatically.
func (g *Guard) CheckAndConsume(scope string, amount int64) error {
	if g == nil {
		return ErrNilGuard
	}
	if amount <= 0 {
		return ErrInvalidAmount
	}
	if err := g.CheckNotPaused(scope); err != nil {
		return err
	}
	v := g.rateLimits.Get(scope)
	if v == nil {
		return nil // no rate limit configured for this scope
	}
	rl := v.(*RateLimit)
	now := time.Now().Unix()
	if now-rl.WindowStart >= rl.WindowSec {
		rl.WindowStart = now
		rl.Consumed = 0
	}
	if rl.Consumed+amount > rl.MaxAmount {
		if rl.AutoPause {
			g.scopePauses.Set(scope, &PauseState{
				Paused:   true,
				Scope:    scope,
				Reason:   "auto-paused: rate limit exceeded",
				PausedAt: now,
			})
			chain.Emit(
				EventRateLimitTripped,
				"scope", scope,
				"attempted", strconv.FormatInt(amount, 10),
				"consumed", strconv.FormatInt(rl.Consumed, 10),
				"max_amount", strconv.FormatInt(rl.MaxAmount, 10),
			)
		}
		return ErrRateLimitExceeded
	}
	rl.Consumed += amount
	return nil
}
