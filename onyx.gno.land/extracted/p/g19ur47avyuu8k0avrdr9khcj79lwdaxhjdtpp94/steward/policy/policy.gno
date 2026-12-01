// Package policy provides a composable, panic-safe policy engine for
// Gno.land treasuries, autonomous agents, and session-key-guarded realms.
//
// It implements:
//   - Per-transaction spend caps and rolling-window spend/tx rate limits
//   - Recipient allowlists and denylists with strict address validation
//   - Native session-key caps & expiry checks via chain/runtime.GetSessionInfo()
//   - Timelock threshold escalation decisions
//   - Overflow-checked arithmetic via math/overflow
//   - Scoped single-call Banker capabilities verified via banker.IsCanonical
package policy

import (
	"chain/runtime"
	"errors"
	"math/overflow"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// Destination policy modes.
const (
	DestOpen      uint8 = 0 // Any valid recipient unless explicitly denylisted.
	DestAllowlist uint8 = 1 // Recipient must be in Allowlist and not in Denylist.
	DestDenylist  uint8 = 2 // Any valid recipient except those in Denylist.
)

// Session-key policy modes aligned with chain/runtime.GetSessionInfo().
const (
	SessionForbidden uint8 = 0 // Reject any session-key signed tx (master key only).
	SessionBounded   uint8 = 1 // Allow session keys with explicit expiry & per-session caps.
	SessionAny       uint8 = 2 // Allow session keys subject to standard Rule limits.
)

// Decision action results.
const (
	ActionExecute  = "EXECUTE"
	ActionTimelock = "TIMELOCK"
	ActionDeny     = "DENY"
)

// Rule configures spending constraints for a Steward mandate or capability.
type Rule struct {
	MaxPerTx          int64     // 0 = no per-tx cap beyond WindowCap
	WindowCap         int64     // 0 = unlimited rolling spend; > 0 = cap per WindowBlocks (or lifetime if WindowBlocks == 0)
	WindowBlocks      int64     // 0 = lifetime cap; > 0 = rolling window length in blocks
	MaxTxsPerWindow   int64     // 0 = unlimited tx count; > 0 = max transactions per window
	TimelockThreshold int64     // 0 = disabled; > 0 = amounts strictly greater than threshold require timelock
	ExpiryHeight      int64     // 0 = never expires; > 0 = blocked once currentHeight > ExpiryHeight
	DestMode          uint8     // DestOpen, DestAllowlist, or DestDenylist
	Allowlist         []address // Allowed recipients when DestMode == DestAllowlist
	Denylist          []address // Blocked recipients in any DestMode
	SessionMode       uint8     // SessionForbidden, SessionBounded, or SessionAny
	SessionPerTxCap   int64     // 0 = falls back to MaxPerTx
	SessionTotalCap   int64     // For SessionBounded: cumulative cap per session key (0 = falls back to WindowCap)
}

// SessionContext captures session-key metadata for policy evaluation.
type SessionContext struct {
	PubKeyAddr address
	ExpiresAt  int64
	AllowPaths []string
	IsSession  bool
}

// CurrentSessionContext reads live session-key metadata from chain/runtime.
func CurrentSessionContext() SessionContext {
	pubAddr, expiresAt, allowPaths, isSession := runtime.GetSessionInfo()
	return SessionContext{
		PubKeyAddr: pubAddr,
		ExpiresAt:  expiresAt,
		AllowPaths: cloneStrings(allowPaths),
		IsSession:  isSession,
	}
}

// Decision is the deterministic output of evaluating a proposed spend.
type Decision struct {
	Allowed          bool
	Action           string
	Reason           string
	WindowRemaining  int64
	SessionRemaining int64
	ResetsInBlocks   int64
}

// Validate verifies that all rule bounds, modes, and addresses are well-formed.
func (r Rule) Validate() error {
	if r.MaxPerTx < 0 || r.WindowCap < 0 || r.WindowBlocks < 0 ||
		r.MaxTxsPerWindow < 0 || r.TimelockThreshold < 0 || r.ExpiryHeight < 0 ||
		r.SessionPerTxCap < 0 || r.SessionTotalCap < 0 {
		return errors.New("policy: negative limit is not allowed")
	}
	if r.WindowBlocks > 0 && r.WindowCap == 0 && r.MaxTxsPerWindow == 0 {
		return errors.New("policy: WindowBlocks requires WindowCap > 0 or MaxTxsPerWindow > 0")
	}
	if r.MaxPerTx > 0 && r.WindowCap > 0 && r.MaxPerTx > r.WindowCap {
		return errors.New("policy: MaxPerTx cannot exceed WindowCap")
	}
	if r.DestMode > DestDenylist {
		return errors.New("policy: invalid destination mode")
	}
	if r.SessionMode > SessionAny {
		return errors.New("policy: invalid session mode")
	}
	if r.DestMode == DestAllowlist && len(r.Allowlist) == 0 {
		return errors.New("policy: DestAllowlist requires at least one allowlisted address")
	}
	if err := validateAddressList(r.Allowlist, "allowlist"); err != nil {
		return err
	}
	if err := validateAddressList(r.Denylist, "denylist"); err != nil {
		return err
	}
	return nil
}

// Clone returns a defensive copy of Rule so callers cannot mutate internal slices.
func (r Rule) Clone() Rule {
	out := r
	if len(r.Allowlist) > 0 {
		out.Allowlist = make([]address, len(r.Allowlist))
		copy(out.Allowlist, r.Allowlist)
	} else {
		out.Allowlist = nil
	}
	if len(r.Denylist) > 0 {
		out.Denylist = make([]address, len(r.Denylist))
		copy(out.Denylist, r.Denylist)
	} else {
		out.Denylist = nil
	}
	return out
}

// ParseAddressCSV parses a comma-separated list of bech32 Gno addresses,
// trimming whitespace, rejecting malformed entries, and deduplicating.
func ParseAddressCSV(csv string) ([]address, error) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, nil
	}
	parts := strings.Split(trimmed, ",")
	seen := make(map[string]bool, len(parts))
	out := make([]address, 0, len(parts))
	for _, raw := range parts {
		item := strings.TrimSpace(raw)
		if item == "" {
			continue
		}
		addr := address(item)
		if !addr.IsValid() {
			return nil, errors.New("policy: invalid address in CSV: " + item)
		}
		if !seen[item] {
			seen[item] = true
			out = append(out, addr)
		}
	}
	return out, nil
}

// FormatAddressCSV renders an address slice as a deterministic comma-separated string.
func FormatAddressCSV(addrs []address) string {
	if len(addrs) == 0 {
		return ""
	}
	parts := make([]string, len(addrs))
	for i, a := range addrs {
		parts[i] = a.String()
	}
	return strings.Join(parts, ",")
}

// WindowTracker tracks rolling-window spend, tx count, lifetime totals, and
// cumulative spend per session pubkey address.
type WindowTracker struct {
	WindowStartHeight int64
	WindowSpent       int64
	WindowTxCount     int64
	TotalSpent        int64
	TotalTxCount      int64
	SessionSpent      *avl.Tree // session pubKeyAddr.String() -> int64
}

// NewWindowTracker initializes a tracker anchored at startHeight.
func NewWindowTracker(startHeight int64) *WindowTracker {
	return &WindowTracker{
		WindowStartHeight: startHeight,
		SessionSpent:      avl.NewTree(),
	}
}

// Clone creates an independent snapshot of WindowTracker (used for rollback).
func (t *WindowTracker) Clone() *WindowTracker {
	if t == nil {
		return NewWindowTracker(0)
	}
	cp := &WindowTracker{
		WindowStartHeight: t.WindowStartHeight,
		WindowSpent:       t.WindowSpent,
		WindowTxCount:     t.WindowTxCount,
		TotalSpent:        t.TotalSpent,
		TotalTxCount:      t.TotalTxCount,
		SessionSpent:      avl.NewTree(),
	}
	if t.SessionSpent != nil {
		t.SessionSpent.Iterate("", "", func(k string, v any) bool {
			cp.SessionSpent.Set(k, v)
			return false
		})
	}
	return cp
}

// EffectiveWindowState computes current window utilization at height without mutating state.
func (t *WindowTracker) EffectiveWindowState(rule Rule, height int64) (spent int64, txs int64, resetsIn int64) {
	if t == nil {
		return 0, 0, rule.WindowBlocks
	}
	if rule.WindowBlocks <= 0 {
		return t.WindowSpent, t.WindowTxCount, 0
	}
	endHeight, ok := overflow.Add64(t.WindowStartHeight, rule.WindowBlocks)
	if !ok || height >= endHeight {
		return 0, 0, rule.WindowBlocks
	}
	rem, ok := overflow.Sub64(endHeight, height)
	if !ok || rem < 0 {
		rem = 0
	}
	return t.WindowSpent, t.WindowTxCount, rem
}

// SessionSpentOf returns cumulative spend recorded for a given session pubkey address.
func (t *WindowTracker) SessionSpentOf(sessionAddr address) int64 {
	if t == nil || t.SessionSpent == nil || sessionAddr == "" {
		return 0
	}
	v := t.SessionSpent.Get(sessionAddr.String())
	if v == nil {
		return 0
	}
	n, ok := v.(int64)
	if !ok {
		return 0
	}
	return n
}

// Evaluate checks whether spending amount to recipient at (height, nowUnix, sess)
// complies with rule given tracker's current state. It does NOT mutate tracker.
func (t *WindowTracker) Evaluate(rule Rule, to address, amount int64, height int64, nowUnix int64, sess SessionContext) Decision {
	effSpent, effTxs, resetsIn := t.EffectiveWindowState(rule, height)
	winRem := remainingCap(rule.WindowCap, effSpent)
	sessRem := sessionRemainingFor(rule, t, sess)

	deny := func(reason string) Decision {
		return Decision{
			Allowed:          false,
			Action:           ActionDeny,
			Reason:           reason,
			WindowRemaining:  winRem,
			SessionRemaining: sessRem,
			ResetsInBlocks:   resetsIn,
		}
	}

	if err := rule.Validate(); err != nil {
		return deny(err.Error())
	}
	if amount <= 0 {
		return deny("amount must be positive")
	}
	if !to.IsValid() {
		return deny("invalid recipient address")
	}
	if rule.ExpiryHeight > 0 && height > rule.ExpiryHeight {
		return deny("mandate expired at height " + strconv.FormatInt(rule.ExpiryHeight, 10))
	}
	if containsAddress(rule.Denylist, to) {
		return deny("recipient is denylisted")
	}
	if rule.DestMode == DestAllowlist && !containsAddress(rule.Allowlist, to) {
		return deny("recipient is not in allowlist")
	}
	if rule.MaxPerTx > 0 && amount > rule.MaxPerTx {
		return deny("amount exceeds max per-tx cap")
	}

	// Session-key firewall enforcement.
	if sess.IsSession {
		if rule.SessionMode == SessionForbidden {
			return deny("session keys forbidden by mandate")
		}
		if !sess.PubKeyAddr.IsValid() {
			return deny("invalid session pubkey address")
		}
		if sess.ExpiresAt > 0 && nowUnix > sess.ExpiresAt {
			return deny("session key expired")
		}
		if rule.SessionMode == SessionBounded {
			if sess.ExpiresAt <= 0 {
				return deny("bounded session mode requires non-zero session expiry")
			}
			perTxCap := rule.SessionPerTxCap
			if perTxCap == 0 {
				perTxCap = rule.MaxPerTx
			}
			if perTxCap > 0 && amount > perTxCap {
				return deny("amount exceeds session per-tx cap")
			}
			totalCap := rule.SessionTotalCap
			if totalCap == 0 {
				totalCap = rule.WindowCap
			}
			if totalCap > 0 {
				prevSess := t.SessionSpentOf(sess.PubKeyAddr)
				newSess, ok := overflow.Add64(prevSess, amount)
				if !ok {
					return deny("session spend overflow")
				}
				if newSess > totalCap {
					return deny("session cumulative cap exceeded")
				}
			}
		}
	}

	// Rolling window spend check.
	newSpent, ok := overflow.Add64(effSpent, amount)
	if !ok {
		return deny("window spend overflow")
	}
	if rule.WindowCap > 0 && newSpent > rule.WindowCap {
		return deny("rolling window spend cap exceeded")
	}

	// Rolling window tx count check.
	newTxs, ok := overflow.Add64(effTxs, 1)
	if !ok {
		return deny("window tx count overflow")
	}
	if rule.MaxTxsPerWindow > 0 && newTxs > rule.MaxTxsPerWindow {
		return deny("rolling window tx count limit exceeded")
	}

	// Lifetime total overflow check.
	if t != nil {
		if _, ok := overflow.Add64(t.TotalSpent, amount); !ok {
			return deny("total spend overflow")
		}
		if _, ok := overflow.Add64(t.TotalTxCount, 1); !ok {
			return deny("total tx count overflow")
		}
	}

	nextWinRem := remainingCap(rule.WindowCap, newSpent)
	nextSessRem := sessRem
	if sess.IsSession && nextSessRem >= 0 {
		rem, ok := overflow.Sub64(nextSessRem, amount)
		if !ok || rem < 0 {
			rem = 0
		}
		nextSessRem = rem
	}

	// Timelock escalation check.
	if rule.TimelockThreshold > 0 && amount > rule.TimelockThreshold {
		return Decision{
			Allowed:          true,
			Action:           ActionTimelock,
			Reason:           "amount exceeds timelock threshold; queued for timelock approval",
			WindowRemaining:  nextWinRem,
			SessionRemaining: nextSessRem,
			ResetsInBlocks:   resetsIn,
		}
	}

	return Decision{
		Allowed:          true,
		Action:           ActionExecute,
		Reason:           "ok",
		WindowRemaining:  nextWinRem,
		SessionRemaining: nextSessRem,
		ResetsInBlocks:   resetsIn,
	}
}

// EvaluateLive evaluates a proposed spend against current chain height, block time,
// and runtime.GetSessionInfo().
func (t *WindowTracker) EvaluateLive(rule Rule, to address, amount int64) Decision {
	return t.Evaluate(rule, to, amount, runtime.ChainHeight(), time.Now().Unix(), CurrentSessionContext())
}

// Record updates the tracker after a spend has passed Evaluate. Panics on overflow.
func (t *WindowTracker) Record(rule Rule, amount int64, height int64, sess SessionContext) {
	if amount <= 0 {
		panic("policy: cannot record non-positive amount")
	}
	if rule.WindowBlocks > 0 {
		endHeight, ok := overflow.Add64(t.WindowStartHeight, rule.WindowBlocks)
		if !ok || height >= endHeight {
			t.WindowStartHeight = height
			t.WindowSpent = 0
			t.WindowTxCount = 0
		}
	}
	t.WindowSpent = overflow.Add64p(t.WindowSpent, amount)
	t.WindowTxCount = overflow.Add64p(t.WindowTxCount, 1)
	t.TotalSpent = overflow.Add64p(t.TotalSpent, amount)
	t.TotalTxCount = overflow.Add64p(t.TotalTxCount, 1)

	if sess.IsSession && sess.PubKeyAddr.IsValid() {
		if t.SessionSpent == nil {
			t.SessionSpent = avl.NewTree()
		}
		prev := t.SessionSpentOf(sess.PubKeyAddr)
		next := overflow.Add64p(prev, amount)
		t.SessionSpent.Set(sess.PubKeyAddr.String(), next)
	}
}

func remainingCap(capAmt, used int64) int64 {
	if capAmt <= 0 {
		return -1 // unlimited
	}
	rem, ok := overflow.Sub64(capAmt, used)
	if !ok || rem < 0 {
		return 0
	}
	return rem
}

func sessionRemainingFor(rule Rule, t *WindowTracker, sess SessionContext) int64 {
	if !sess.IsSession {
		return -1
	}
	if rule.SessionMode == SessionForbidden {
		return 0
	}
	totalCap := rule.SessionTotalCap
	if totalCap == 0 {
		totalCap = rule.WindowCap
	}
	if totalCap <= 0 {
		return -1
	}
	used := int64(0)
	if t != nil {
		used = t.SessionSpentOf(sess.PubKeyAddr)
	}
	rem, ok := overflow.Sub64(totalCap, used)
	if !ok || rem < 0 {
		return 0
	}
	return rem
}

func validateAddressList(addrs []address, label string) error {
	seen := make(map[string]bool, len(addrs))
	for _, a := range addrs {
		if !a.IsValid() {
			return errors.New("policy: invalid address in " + label)
		}
		s := a.String()
		if seen[s] {
			return errors.New("policy: duplicate address in " + label)
		}
		seen[s] = true
	}
	return nil
}

func containsAddress(list []address, target address) bool {
	for _, a := range list {
		if a == target {
			return true
		}
	}
	return false
}

func cloneStrings(src []string) []string {
	if len(src) == 0 {
		return nil
	}
	out := make([]string, len(src))
	copy(out, src)
	return out
}
