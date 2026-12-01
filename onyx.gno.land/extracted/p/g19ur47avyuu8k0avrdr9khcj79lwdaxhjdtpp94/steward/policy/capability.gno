package policy

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"time"
)

// Event names emitted by ScopedCapability.
const (
	EventCapabilitySend  = "StewardCapabilitySend"
	EventCapabilityClose = "StewardCapabilityClose"
)

// AssertCanonicalBanker enforces that b is a real bank-keeper-backed Banker
// created via banker.NewBanker, rejecting mock or no-op Banker implementations.
func AssertCanonicalBanker(b banker.Banker) {
	if !banker.IsCanonical(b) {
		panic("policy: banker is not the canonical chain/banker.Banker")
	}
}

// ScopedCapability is a revocable, policy-bounded spending capability wrapping
// a canonical banker.Banker. Compared to basic allowance wrappers, it enforces:
//   - destination allowlists / denylists
//   - block-height expiry
//   - rolling-window spend & tx-count caps
//   - session-key constraints via chain/runtime.GetSessionInfo()
//   - safe rollback of tracker state if inner.SendCoins panics
//
// Always pass *ScopedCapability (pointer) so Close() synchronously invalidates
// every reference, typically via `defer cap.Close()`.
type ScopedCapability struct {
	inner   banker.Banker // unexported so callees cannot unwrap
	payer   address
	denom   string
	rule    Rule
	tracker *WindowTracker
	closed  bool
}

// NewScopedCapability constructs a bounded spending capability over a canonical Banker.
func NewScopedCapability(inner banker.Banker, payer address, denom string, rule Rule) *ScopedCapability {
	AssertCanonicalBanker(inner)
	if !payer.IsValid() {
		panic("policy: invalid payer address")
	}
	if denom == "" {
		panic("policy: denom cannot be empty")
	}
	if err := rule.Validate(); err != nil {
		panic(err.Error())
	}
	return &ScopedCapability{
		inner:   inner,
		payer:   payer,
		denom:   denom,
		rule:    rule.Clone(),
		tracker: NewWindowTracker(runtime.ChainHeight()),
	}
}

// Send executes a policy-checked transfer from payer to to in c.denom.
// Panics if closed, if the policy denies or requires timelock escalation,
// or if inner.SendCoins fails.
func (c *ScopedCapability) Send(to address, amount int64) {
	c.SendWithContext(to, amount, runtime.ChainHeight(), time.Now().Unix(), CurrentSessionContext())
}

// SendWithContext executes a policy-checked transfer with explicit height/time/session context.
func (c *ScopedCapability) SendWithContext(to address, amount int64, height int64, nowUnix int64, sess SessionContext) {
	if c.closed {
		panic("policy: capability closed")
	}
	dec := c.tracker.Evaluate(c.rule, to, amount, height, nowUnix, sess)
	if dec.Action != ActionExecute {
		panic("policy: capability send blocked: " + dec.Reason)
	}

	// Snapshot tracker before external Banker call so any recovered panic
	// cannot leave inflated window counters for a transfer that did not occur.
	prevTracker := c.tracker.Clone()
	c.tracker.Record(c.rule, amount, height, sess)

	defer func() {
		if r := recover(); r != nil {
			c.tracker = prevTracker
			panic(r)
		}
	}()

	coins := chain.NewCoins(chain.NewCoin(c.denom, amount))
	c.inner.SendCoins(c.payer, to, coins)

	chain.Emit(EventCapabilitySend,
		"payer", c.payer.String(),
		"to", to.String(),
		"denom", c.denom,
		"amount", strconv.FormatInt(amount, 10),
		"window_spent", strconv.FormatInt(c.tracker.WindowSpent, 10),
	)
}

// Close permanently revokes this capability. Safe and idempotent to call multiple times.
func (c *ScopedCapability) Close() {
	if c.closed {
		return
	}
	c.closed = true
	chain.Emit(EventCapabilityClose,
		"payer", c.payer.String(),
		"denom", c.denom,
		"total_spent", strconv.FormatInt(c.tracker.TotalSpent, 10),
	)
}

// Closed reports whether Close() has been called.
func (c *ScopedCapability) Closed() bool {
	return c.closed
}

// Payer returns the source address debited by this capability.
func (c *ScopedCapability) Payer() address {
	return c.payer
}

// Denom returns the coin denomination enforced by this capability.
func (c *ScopedCapability) Denom() string {
	return c.denom
}

// Rule returns a defensive copy of the capability's Rule.
func (c *ScopedCapability) Rule() Rule {
	return c.rule.Clone()
}

// RemainingInWindow returns remaining spendable units in the current rolling window
// (-1 if WindowCap == 0).
func (c *ScopedCapability) RemainingInWindow() int64 {
	return c.RemainingInWindowAt(runtime.ChainHeight())
}

// RemainingInWindowAt returns remaining spendable units at the given block height
// (-1 if WindowCap == 0).
func (c *ScopedCapability) RemainingInWindowAt(height int64) int64 {
	spent, _, _ := c.tracker.EffectiveWindowState(c.rule, height)
	return remainingCap(c.rule.WindowCap, spent)
}
