package policy

import "errors"

// Machine-readable verdict codes returned by EvaluateSpend.
// Shared verbatim across the on-chain realm, local Go simulator, x402 guardrail,
// and ochyro-mcp server so every layer speaks the exact same protocol.
const (
	CodeOK                    = "OK"
	CodeNeedsApproval         = "NEEDS_APPROVAL"
	CodeVaultFrozen           = "ERR_FROZEN"
	CodeKeyRevoked            = "ERR_REVOKED"
	CodeNativeSessionRequired = "ERR_NATIVE_SESSION_REQUIRED"
	CodeExpired               = "ERR_EXPIRED"
	CodeInvalidAmount         = "ERR_INVALID_AMOUNT"
	CodeInsufficientBalance   = "ERR_INSUFFICIENT_BALANCE"
	CodeRecipientDenied       = "ERR_RECIPIENT_DENIED"
	CodeCooldown              = "ERR_COOLDOWN"
	CodeTxCapExceeded         = "ERR_TX_CAP"
	CodeWindowCapExceeded     = "ERR_WINDOW_CAP"
)

// Validation errors returned by ValidatePolicy when configuring a session policy.
var (
	ErrInvalidMaxPerTx        = errors.New("policy: MaxPerTx must be > 0")
	ErrInvalidInstantCap      = errors.New("policy: InstantCap must be >= 0 and <= MaxPerTx")
	ErrInvalidMaxPerWindow    = errors.New("policy: MaxPerWindow must be >= MaxPerTx")
	ErrInvalidWindowBlocks    = errors.New("policy: WindowBlocks must be > 0")
	ErrInvalidCooldownBlocks  = errors.New("policy: CooldownBlocks must be >= 0")
	ErrInvalidExpiresAtHeight = errors.New("policy: ExpiresAtHeight must be >= 0")
	ErrEmptyRecipientEntry    = errors.New("policy: AllowedRecipients contains an empty entry")
)
