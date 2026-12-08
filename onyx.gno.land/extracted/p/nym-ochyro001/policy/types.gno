package policy

// Policy defines the immutable/owner-managed spending guardrails for a single
// AI agent key or native GnoVM protocol session key.
type Policy struct {
	// MaxPerTx is the hard maximum ugnot allowed in a single Spend call (> 0).
	MaxPerTx int64

	// InstantCap enables 2-tier approval:
	//   - If InstantCap == 0: every valid spend <= MaxPerTx executes immediately.
	//   - If 0 < InstantCap < MaxPerTx: spends <= InstantCap execute immediately,
	//     while InstantCap < amount <= MaxPerTx return CodeNeedsApproval and
	//     must be co-signed by the vault owner.
	InstantCap int64

	// MaxPerWindow is the hard maximum ugnot allowed across any sliding
	// WindowBlocks span (>= MaxPerTx).
	MaxPerWindow int64

	// WindowBlocks is the length of one sliding window epoch in blocks (> 0).
	// Example: 17280 blocks (~24h at ~5s blocks).
	WindowBlocks int64

	// CooldownBlocks is the minimum number of blocks required between consecutive
	// spends by this key (0 disables cooldown).
	CooldownBlocks int64

	// ExpiresAtHeight is the block height at which this key automatically dies
	// (currentHeight >= ExpiresAtHeight is rejected; 0 disables height expiry).
	ExpiresAtHeight int64

	// AllowedRecipients lists the exact recipient addresses permitted to receive
	// funds when RequireAllowlist is true.
	AllowedRecipients []string

	// RequireAllowlist enforces fail-closed destination filtering.
	// When true, an empty AllowedRecipients list denies ALL recipients.
	RequireAllowlist bool

	// RequireNativeSession, when true, requires the transaction to be signed by
	// a protocol-level GnoVM session key (chain/runtime.GetSessionInfo() -> isSession == true).
	RequireNativeSession bool

	// Revoked permanently kills this session key (panic switch).
	Revoked bool
}

// SessionContext carries GnoVM runtime session metadata from chain/runtime.GetSessionInfo()
// together with the current block timestamp so pure policy evaluation stays 100% deterministic
// and testable without mocking chain state.
type SessionContext struct {
	IsNativeSession bool
	SessionPubKey   string
	NativeExpiresAt int64 // Unix timestamp from GetSessionInfo() (0 = no native expiry)
	CurrentUnixTime int64 // Current block unix time (0 = skip unix check)
}

// WindowState tracks spend totals across two adjacent epochs to compute a
// weighted sliding window, eliminating the classic 200% epoch-boundary double-drain.
type WindowState struct {
	CurrentEpoch      int64 // floor(height / WindowBlocks)
	CurrentEpochSpent int64 // ugnot spent inside CurrentEpoch
	PrevEpoch         int64 // previous epoch index
	PrevEpochSpent    int64 // ugnot spent inside PrevEpoch
	LastSpendHeight   int64 // block height of most recent spend (0 = never spent)
	TotalSpent        int64 // lifetime ugnot spent by this key
	SpendCount        int64 // lifetime number of executed spends
}

// Verdict is the structured result of EvaluateSpend, consumed by both the
// on-chain vault realm and the off-chain Go simulator / MCP server.
type Verdict struct {
	Allowed           bool
	RequiresApproval  bool
	Code              string
	Reason            string
	EffectiveWindow   int64 // conservative weighted spend in the current sliding window
	RemainingInWindow int64 // remaining ugnot budget in the current sliding window
	CooldownRemaining int64 // blocks left until cooldown clears (0 if ready)
}

// Clone returns a defensive copy of Policy so callers cannot mutate slices in place.
func (p Policy) Clone() Policy {
	cp := p
	if len(p.AllowedRecipients) > 0 {
		cp.AllowedRecipients = make([]string, len(p.AllowedRecipients))
		copy(cp.AllowedRecipients, p.AllowedRecipients)
	} else {
		cp.AllowedRecipients = nil
	}
	return cp
}

// HasRecipient reports whether recipient is present in p.AllowedRecipients.
func (p Policy) HasRecipient(recipient string) bool {
	if recipient == "" {
		return false
	}
	for _, r := range p.AllowedRecipients {
		if r == recipient {
			return true
		}
	}
	return false
}
