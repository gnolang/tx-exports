// Package crossguard provides a deterministic, composable cross-realm and
// session-key policy firewall for Gno.land (v1.8.1+).
//
// Any Gno realm can import this pure package to enforce:
//   - Unforgeable crossing-boundary checks via non-crossing (_ int, rlm realm) + rlm.IsCurrent()
//   - Caller class filtering (EOA MsgCall vs ephemeral MsgRun vs deployed CodeRealm)
//   - Native v1.8.1 protocol Session Key enforcement via chain/runtime.GetSessionInfo()
//   - Per-transaction caps, rolling time-window spend budgets, and call-rate limits
//   - Recipient allowlists to stop compromised AI agents from draining to attacker addresses
//   - High-value Timelock queueing with owner/guardian cancellation
//   - Instant Guardian circuit breaker (pause/unpause) without granting treasury admin rights
//   - Bounded on-chain audit log, chain.Emit telemetry, and native gnoweb Markdown rendering
package crossguard

import "errors"

// CallerClass categorizes the immediate caller observed at the realm crossing boundary.
type CallerClass string

const (
	CallerUserCall     CallerClass = "USER_CALL"
	CallerEphemeralRun CallerClass = "EPHEMERAL_RUN"
	CallerCodeRealm    CallerClass = "CODE_REALM"
	CallerUnknown      CallerClass = "UNKNOWN"
)

// ReasonCode is a deterministic machine-readable verdict code emitted on every check.
type ReasonCode string

const (
	ReasonAllowed             ReasonCode = "ALLOWED"
	ReasonInvalidRealmContext ReasonCode = "ERR_INVALID_REALM_CONTEXT"
	ReasonPaused              ReasonCode = "ERR_CIRCUIT_BREAKER_PAUSED"
	ReasonInvalidAmount       ReasonCode = "ERR_INVALID_AMOUNT"
	ReasonEphemeralBlocked    ReasonCode = "ERR_EPHEMERAL_RUN_BLOCKED"
	ReasonRealmNotAllowed     ReasonCode = "ERR_CALLER_REALM_NOT_ALLOWED"
	ReasonCallerNotAllowed    ReasonCode = "ERR_CALLER_ADDR_NOT_ALLOWED"
	ReasonRecipientNotAllowed ReasonCode = "ERR_RECIPIENT_NOT_ALLOWED"
	ReasonSessionRevoked      ReasonCode = "ERR_SESSION_REVOKED"
	ReasonSessionNoExpiry     ReasonCode = "ERR_SESSION_IMMORTAL_BLOCKED"
	ReasonSessionExpired      ReasonCode = "ERR_SESSION_EXPIRED"
	ReasonSessionSpendCap     ReasonCode = "ERR_SESSION_SPEND_CAP_EXCEEDED"
	ReasonSessionCallCap      ReasonCode = "ERR_SESSION_CALL_CAP_EXCEEDED"
	ReasonTimelockRequired    ReasonCode = "ERR_TIMELOCK_REQUIRED"
	ReasonPerTxCap            ReasonCode = "ERR_PER_TX_CAP_EXCEEDED"
	ReasonWindowBudget        ReasonCode = "ERR_WINDOW_BUDGET_EXCEEDED"
	ReasonRateLimit           ReasonCode = "ERR_RATE_LIMIT_EXCEEDED"
	ReasonWindowCapacity      ReasonCode = "ERR_WINDOW_BUFFER_FULL"
)

// EventTypeDecision is the chain.Emit event type fired on every policy evaluation.
const (
	EventTypeDecision = "CrossGuardDecision"
	EventTypePaused   = "CrossGuardPaused"
	EventTypeUnpaused = "CrossGuardUnpaused"
	EventTypeQueued   = "CrossGuardQueued"
	EventTypeExecuted = "CrossGuardExecuted"
	EventTypeCanceled = "CrossGuardCanceled"
)

var (
	ErrUnauthorized   = errors.New("crossguard: unauthorized caller")
	ErrInvalidPolicy  = errors.New("crossguard: invalid policy parameters")
	ErrInvalidAddress = errors.New("crossguard: invalid address")
	ErrInvalidPkgPath = errors.New("crossguard: invalid realm package path")
	ErrQueueNotFound  = errors.New("crossguard: queued action not found")
	ErrQueueNotReady  = errors.New("crossguard: timelock delay has not elapsed")
	ErrQueueSettled   = errors.New("crossguard: queued action already executed or canceled")
	ErrPolicyBlocked  = errors.New("crossguard: blocked by policy firewall")
)

// Policy defines deterministic firewall bounds enforced by Engine.
// Zero values disable the respective numeric limit unless noted.
type Policy struct {
	// Boundary controls
	DenyEphemeralRun   bool // Block ad-hoc `gnokey maketx run` (/e/) scripts
	AllowCodeRealms    bool // Permit deployed CodeRealms (must also be in AllowedRealms)
	RestrictCallers    bool // Require direct EOA callers to be in AllowedCallers (or owner)
	RestrictRecipients bool // Require non-empty Request.Recipient to be in AllowedRecipients

	// Spend & velocity limits (denominated in ugnot)
	MaxPerTx          int64 // Hard per-transaction limit (0 = unlimited)
	WindowSeconds     int64 // Rolling window length in seconds (e.g. 3600)
	MaxPerWindow      int64 // Cumulative spend limit within WindowSeconds (0 = unlimited)
	MaxCallsPerWindow int64 // Max allowed calls within WindowSeconds (0 = unlimited)

	// High-value timelock controls
	TimelockThreshold int64 // Direct spends > TimelockThreshold must be queued (0 = disabled)
	TimelockDelaySec  int64 // Seconds a queued action must wait before execution

	// Gno v1.8.1 native Session Key controls (runtime.GetSessionInfo)
	RequireSessionExpiry bool  // Reject immortal session keys (expiresAt == 0)
	SessionMaxSpend      int64 // Cumulative spend cap per session key (0 = unlimited)
	SessionMaxCalls      int64 // Cumulative call cap per session key (0 = unlimited)
}

// DefaultAgentPolicy returns a sensible production-oriented policy for an
// AI Agent / automated cross-realm treasury (denominated in ugnot; 1 GNOT = 1,000,000 ugnot).
func DefaultAgentPolicy() Policy {
	return Policy{
		DenyEphemeralRun:     true,
		AllowCodeRealms:      true,
		RestrictCallers:      true,
		RestrictRecipients:   true,
		MaxPerTx:             250_000,   // 0.25 GNOT per direct tx
		WindowSeconds:        3600,      // 1-hour rolling window
		MaxPerWindow:         1_000_000, // 1.00 GNOT per hour
		MaxCallsPerWindow:    10,        // max 10 calls/hour
		TimelockThreshold:    200_000,   // > 0.20 GNOT requires timelock queue
		TimelockDelaySec:     60,        // 60s demo timelock window (configurable)
		RequireSessionExpiry: true,
		SessionMaxSpend:      500_000, // 0.50 GNOT lifetime cap per session key
		SessionMaxCalls:      5,       // 5 calls lifetime cap per session key
	}
}

// Validate checks that all policy bounds are non-negative and internally consistent.
func (p Policy) Validate() error {
	if p.MaxPerTx < 0 || p.WindowSeconds < 0 || p.MaxPerWindow < 0 ||
		p.MaxCallsPerWindow < 0 || p.TimelockThreshold < 0 || p.TimelockDelaySec < 0 ||
		p.SessionMaxSpend < 0 || p.SessionMaxCalls < 0 {
		return ErrInvalidPolicy
	}
	if p.MaxPerWindow > 0 && p.WindowSeconds == 0 {
		return ErrInvalidPolicy
	}
	if p.MaxCallsPerWindow > 0 && p.WindowSeconds == 0 {
		return ErrInvalidPolicy
	}
	if p.TimelockThreshold > 0 && p.TimelockDelaySec == 0 {
		return ErrInvalidPolicy
	}
	return nil
}

// SessionMeta mirrors chain/runtime.GetSessionInfo() so live transactions use
// real protocol session metadata while unit tests can inject deterministic sessions.
type SessionMeta struct {
	PubKeyAddr address
	ExpiresAt  int64
	AllowPaths []string
	IsSession  bool
}

// SessionUsage tracks cumulative activity for a single protocol Session Key.
type SessionUsage struct {
	PubKeyAddr address
	Spent      int64
	Calls      int64
	LastUsedAt int64
}

// Request describes a guarded operation submitted to Engine.
type Request struct {
	Action    string
	Recipient address
	Amount    int64 // ugnot
	Memo      string
}

// Decision captures the full deterministic verdict for an evaluated request.
type Decision struct {
	ID            uint64
	Timestamp     int64
	BlockHeight   int64
	Allowed       bool
	Reason        ReasonCode
	CallerAddr    address
	CallerPkgPath string
	CallerClass   CallerClass
	SessionKey    address
	IsSession     bool
	Action        string
	Recipient     address
	Amount        int64
	Memo          string
}

// QueuedAction represents a high-value operation waiting in the timelock queue.
type QueuedAction struct {
	ID            uint64
	Proposer      address
	CallerPkgPath string
	Action        string
	Recipient     address
	Amount        int64
	Memo          string
	QueuedAt      int64
	ExecutableAt  int64
	Executed      bool
	Canceled      bool
}

// Stats provides a snapshot of live firewall metrics and rolling-window utilization.
type Stats struct {
	Paused             bool
	PauseReason        string
	PausedAt           int64
	WindowSpendUsed    int64
	WindowSpendCap     int64
	WindowCallsUsed    int64
	WindowCallsCap     int64
	TotalAllowed       uint64
	TotalDenied        uint64
	TotalVolumeAllowed int64
	TotalVolumeBlocked int64
	PendingQueued      int
	AllowedRealmCount  int
	AllowedCallerCount int
	AllowedRecipCount  int
	RevokedSessCount   int
}
