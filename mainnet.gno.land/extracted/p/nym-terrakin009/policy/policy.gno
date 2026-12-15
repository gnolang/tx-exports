// Package policy implements a deterministic, block-height-bounded policy
// evaluator and sliding-window spend tracker for autonomous agents on Gno.land.
//
// It is pure (/p/) and stateless with respect to chain persistence, so any realm
// can import it to dry-run or enforce spending rules with identical semantics.
package policy

import (
	"errors"
	"math"
	"strconv"
	"strings"

	"gno.land/p/nt/ufmt/v0"
)

// Outcome classifies an evaluated agent action.
type Outcome string

const (
	OutcomeAllowInstant    Outcome = "ALLOW_INSTANT"
	OutcomeEscalatePending Outcome = "ESCALATE_PENDING"
	OutcomeDeny            Outcome = "DENY"
)

// Machine-readable reason codes emitted on every Decision.
const (
	ReasonOK                   = "OK"
	ReasonPolicyFrozen         = "POLICY_FROZEN"
	ReasonExpired              = "POLICY_EXPIRED"
	ReasonInvalidAmount        = "INVALID_AMOUNT"
	ReasonInvalidRecipient     = "INVALID_RECIPIENT"
	ReasonExceedsHardCap       = "EXCEEDS_HARD_CAP"
	ReasonExceedsAutoApprove   = "EXCEEDS_AUTO_APPROVE"
	ReasonWindowExceeded       = "WINDOW_BUDGET_EXCEEDED"
	ReasonRecipientNotAllowed  = "RECIPIENT_NOT_ALLOWED"
	ReasonNewRecipientEscalate = "NEW_RECIPIENT_ESCALATE"
	ReasonActionNotAllowed     = "ACTION_NOT_ALLOWED"
	ReasonOverflow             = "AMOUNT_OVERFLOW"
)

// Policy defines deterministic guardrails for an agent mandate.
type Policy struct {
	AutoApproveMax       int64     // <= this amount executes immediately (if allowlists/window pass)
	HardCapMax           int64     // > this amount is always denied; 0 disables hard cap if AutoApproveMax == 0 (see Validate)
	WindowBlocks         int64     // rolling window size in blocks; 0 disables rolling window cap
	WindowBudget         int64     // max ugnot allowed across WindowBlocks; 0 disables rolling window cap
	AllowedRecipients    []address // empty means any valid recipient is permitted
	EscalateNewRecipient bool      // if true and AllowedRecipients is non-empty, unlisted recipients escalate instead of deny
	AllowedActions       []string  // empty means any action tag is permitted
	ExpiryHeight         int64     // 0 means no expiry; >0 expires when CurrentHeight > ExpiryHeight
	Frozen               bool      // kill-switch flag; overrides all permissions
}

// Validate checks static policy invariants before storing or evaluating.
func (p Policy) Validate() error {
	if p.AutoApproveMax < 0 {
		return errors.New("auto_approve_max must be >= 0")
	}
	if p.HardCapMax <= 0 {
		return errors.New("hard_cap_max must be > 0")
	}
	if p.AutoApproveMax > p.HardCapMax {
		return errors.New("auto_approve_max cannot exceed hard_cap_max")
	}
	if p.WindowBlocks < 0 || p.WindowBudget < 0 {
		return errors.New("window parameters must be >= 0")
	}
	if (p.WindowBlocks > 0 && p.WindowBudget == 0) || (p.WindowBlocks == 0 && p.WindowBudget > 0) {
		return errors.New("window_blocks and window_budget must both be 0 or both > 0")
	}
	if p.WindowBudget > 0 && p.HardCapMax > p.WindowBudget {
		return errors.New("hard_cap_max cannot exceed window_budget when window is enabled")
	}
	if p.ExpiryHeight < 0 {
		return errors.New("expiry_height must be >= 0")
	}
	for _, r := range p.AllowedRecipients {
		if !r.IsValid() {
			return errors.New("allowed_recipients contains invalid address")
		}
	}
	for _, a := range p.AllowedActions {
		if strings.TrimSpace(a) == "" {
			return errors.New("allowed_actions contains empty action tag")
		}
	}
	return nil
}

// WindowEntry records one executed spend at a specific block height.
type WindowEntry struct {
	Height int64
	Amount int64
}

// WindowTracker tracks executed spend amounts over a sliding block window.
type WindowTracker struct {
	entries []WindowEntry
}

// NewWindowTracker initializes an empty WindowTracker.
func NewWindowTracker() *WindowTracker {
	return &WindowTracker{}
}

// Prune drops entries outside the active window [currentHeight - windowBlocks + 1, currentHeight].
// An entry recorded at height h0 rolls off once currentHeight >= h0 + windowBlocks.
func (wt *WindowTracker) Prune(currentHeight, windowBlocks int64) {
	if wt == nil || len(wt.entries) == 0 || windowBlocks <= 0 {
		return
	}
	cutoff := currentHeight - windowBlocks
	kept := wt.entries[:0]
	for _, e := range wt.entries {
		if e.Height > cutoff {
			kept = append(kept, e)
		}
	}
	wt.entries = kept
}

// SpentInWindow sums all active entries inside the sliding window without mutating state.
func (wt *WindowTracker) SpentInWindow(currentHeight, windowBlocks int64) (int64, bool) {
	if wt == nil || len(wt.entries) == 0 || windowBlocks <= 0 {
		return 0, true
	}
	cutoff := currentHeight - windowBlocks
	var total int64
	for _, e := range wt.entries {
		if e.Height > cutoff {
			sum, ok := SafeAddInt64(total, e.Amount)
			if !ok {
				return math.MaxInt64, false
			}
			total = sum
		}
	}
	return total, true
}

// Record prunes expired entries (when windowBlocks > 0) and appends a new spend entry.
// When rolling windows are disabled (windowBlocks <= 0), it clears any stale entries
// and returns immediately to prevent unbounded state growth.
func (wt *WindowTracker) Record(height, amount, windowBlocks int64) {
	if wt == nil || amount <= 0 {
		return
	}
	if windowBlocks <= 0 {
		wt.entries = nil
		return
	}
	wt.Prune(height, windowBlocks)
	wt.entries = append(wt.entries, WindowEntry{
		Height: height,
		Amount: amount,
	})
}

// EntriesCount returns the number of entries currently held in the tracker.
func (wt *WindowTracker) EntriesCount() int {
	if wt == nil {
		return 0
	}
	return len(wt.entries)
}

// Clone returns a deep copy of the tracker for simulation or isolation.
func (wt *WindowTracker) Clone() *WindowTracker {
	if wt == nil {
		return NewWindowTracker()
	}
	cp := make([]WindowEntry, len(wt.entries))
	copy(cp, wt.entries)
	return &WindowTracker{entries: cp}
}

// Request represents a proposed agent action/spend to be evaluated.
type Request struct {
	Recipient     address
	Amount        int64
	ActionTag     string
	CurrentHeight int64
}

// Decision is the deterministic output of Evaluate.
type Decision struct {
	Outcome         Outcome
	ReasonCode      string
	Reason          string
	WindowUsed      int64
	WindowRemaining int64
}

// Evaluate checks req against p and tracker in strict fail-closed priority order.
// It never mutates tracker.
func Evaluate(p Policy, tracker *WindowTracker, req Request) Decision {
	windowUsed := int64(0)
	windowRem := int64(0)
	if p.WindowBlocks > 0 && p.WindowBudget > 0 {
		used, ok := tracker.SpentInWindow(req.CurrentHeight, p.WindowBlocks)
		if !ok {
			return Decision{
				Outcome:         OutcomeDeny,
				ReasonCode:      ReasonOverflow,
				Reason:          "rolling window sum overflow",
				WindowUsed:      math.MaxInt64,
				WindowRemaining: 0,
			}
		}
		windowUsed = used
		if p.WindowBudget > used {
			windowRem = p.WindowBudget - used
		}
	}

	makeDecision := func(out Outcome, code, msg string) Decision {
		return Decision{
			Outcome:         out,
			ReasonCode:      code,
			Reason:          msg,
			WindowUsed:      windowUsed,
			WindowRemaining: windowRem,
		}
	}

	if p.Frozen {
		return makeDecision(OutcomeDeny, ReasonPolicyFrozen, "mandate or vault is frozen")
	}

	if p.ExpiryHeight > 0 && req.CurrentHeight > p.ExpiryHeight {
		return makeDecision(
			OutcomeDeny,
			ReasonExpired,
			ufmt.Sprintf("mandate expired at block %d (current %d)", p.ExpiryHeight, req.CurrentHeight),
		)
	}

	if !req.Recipient.IsValid() {
		return makeDecision(OutcomeDeny, ReasonInvalidRecipient, "recipient address is invalid")
	}

	if req.Amount <= 0 {
		return makeDecision(OutcomeDeny, ReasonInvalidAmount, "amount must be positive")
	}

	if len(p.AllowedActions) > 0 && !containsString(p.AllowedActions, req.ActionTag) {
		return makeDecision(
			OutcomeDeny,
			ReasonActionNotAllowed,
			ufmt.Sprintf("action tag %q is not in allowlist", req.ActionTag),
		)
	}

	if p.HardCapMax > 0 && req.Amount > p.HardCapMax {
		return makeDecision(
			OutcomeDeny,
			ReasonExceedsHardCap,
			ufmt.Sprintf("amount %d exceeds hard cap %d", req.Amount, p.HardCapMax),
		)
	}

	if p.WindowBlocks > 0 && p.WindowBudget > 0 {
		projected, ok := SafeAddInt64(windowUsed, req.Amount)
		if !ok {
			return makeDecision(OutcomeDeny, ReasonOverflow, "window budget addition overflow")
		}
		if projected > p.WindowBudget {
			return makeDecision(
				OutcomeDeny,
				ReasonWindowExceeded,
				ufmt.Sprintf("projected window spend %d exceeds budget %d", projected, p.WindowBudget),
			)
		}
	}

	if len(p.AllowedRecipients) > 0 && !containsAddress(p.AllowedRecipients, req.Recipient) {
		if p.EscalateNewRecipient {
			return makeDecision(
				OutcomeEscalatePending,
				ReasonNewRecipientEscalate,
				"unlisted recipient requires human approval",
			)
		}
		return makeDecision(
			OutcomeDeny,
			ReasonRecipientNotAllowed,
			"recipient is not in allowlist",
		)
	}

	if req.Amount > p.AutoApproveMax {
		return makeDecision(
			OutcomeEscalatePending,
			ReasonExceedsAutoApprove,
			ufmt.Sprintf("amount %d exceeds auto-approve cap %d", req.Amount, p.AutoApproveMax),
		)
	}

	return makeDecision(OutcomeAllowInstant, ReasonOK, "within autonomous mandate limits")
}

// SafeAddInt64 adds two non-negative int64 values without signed overflow.
func SafeAddInt64(a, b int64) (int64, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	if a > math.MaxInt64-b {
		return 0, false
	}
	return a + b, true
}

// ParseAddressCSV parses a comma-separated list of bech32 addresses.
// Empty input returns an empty slice and nil error.
func ParseAddressCSV(csv string) ([]address, error) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, nil
	}
	parts := strings.Split(trimmed, ",")
	out := make([]address, 0, len(parts))
	for _, raw := range parts {
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		addr := address(s)
		if !addr.IsValid() {
			return nil, errors.New("invalid address in csv: " + s)
		}
		out = append(out, addr)
	}
	return out, nil
}

// ParseTagsCSV parses comma-separated action tags, deduplicating blanks.
func ParseTagsCSV(csv string) []string {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil
	}
	parts := strings.Split(trimmed, ",")
	out := make([]string, 0, len(parts))
	for _, raw := range parts {
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		out = append(out, s)
	}
	return out
}

// FormatUGNOT renders an integer ugnot amount as a human-readable GNOT string.
func FormatUGNOT(amount int64) string {
	neg := amount < 0
	if neg {
		amount = -amount
	}
	whole := amount / 1_000_000
	frac := amount % 1_000_000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	fracStr = strings.TrimRight(fracStr, "0")
	prefix := ""
	if neg {
		prefix = "-"
	}
	if fracStr == "" {
		return prefix + strconv.FormatInt(whole, 10) + " GNOT"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

func containsAddress(list []address, target address) bool {
	for _, a := range list {
		if a == target {
			return true
		}
	}
	return false
}

func containsString(list []string, target string) bool {
	for _, s := range list {
		if s == target {
			return true
		}
	}
	return false
}
