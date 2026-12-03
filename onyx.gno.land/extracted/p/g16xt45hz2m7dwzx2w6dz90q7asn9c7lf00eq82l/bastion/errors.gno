package bastion

import "errors"

var (
	// Auth & realm boundary errors
	ErrNilGuard             = errors.New("bastion: nil guard")
	ErrInvalidRealmContext  = errors.New("bastion: realm argument must be caller's current realm")
	ErrUnauthorized         = errors.New("bastion: unauthorized caller")
	ErrCallerPolicyViolation = errors.New("bastion: caller violates role origin/realm policy")
	ErrInvalidAddress       = errors.New("bastion: invalid address")
	ErrInvalidRole          = errors.New("bastion: invalid role name")
	ErrRoleExpired          = errors.New("bastion: role assignment has expired")
	ErrCannotRemoveLastAdmin = errors.New("bastion: cannot remove the last active admin")

	// Circuit breaker & rate limit errors
	ErrPaused               = errors.New("bastion: guard is globally paused")
	ErrScopePaused          = errors.New("bastion: action scope is paused")
	ErrInvalidScope         = errors.New("bastion: invalid scope name")
	ErrInvalidRateLimit     = errors.New("bastion: rate limit maxAmount and windowSec must be positive")
	ErrInvalidAmount        = errors.New("bastion: amount must be positive")
	ErrRateLimitExceeded    = errors.New("bastion: rate limit exceeded")

	// Timelock & multisig queue errors
	ErrInvalidDelay           = errors.New("bastion: delay is below minimum timelock delay")
	ErrInvalidGracePeriod     = errors.New("bastion: grace period must be positive")
	ErrInvalidThreshold       = errors.New("bastion: approval threshold must be >= 1")
	ErrInvalidOperation       = errors.New("bastion: target and action must be non-empty")
	ErrOperationNotFound      = errors.New("bastion: operation not found")
	ErrOperationNotPending    = errors.New("bastion: operation is not pending")
	ErrOperationNotReady      = errors.New("bastion: operation timelock delay has not elapsed")
	ErrOperationExpired       = errors.New("bastion: operation grace period has expired")
	ErrAlreadyApproved        = errors.New("bastion: caller has already approved this operation")
	ErrInsufficientApprovals  = errors.New("bastion: insufficient approvals to execute operation")
)
