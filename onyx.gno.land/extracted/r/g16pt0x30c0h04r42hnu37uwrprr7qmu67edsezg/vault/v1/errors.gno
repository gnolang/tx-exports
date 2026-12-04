package vault

import "errors"

// Every failed call aborts with one of these, so clients can tell the
// reasons apart by message.
var (
	ErrRealmNotCurrent      = errors.New("vault: the realm passed is not the current caller's")
	ErrVaultExists          = errors.New("vault: this address already has a vault")
	ErrVaultNotFound        = errors.New("vault: this address has no vault")
	ErrInvalidGuardian      = errors.New("vault: guardian must be a valid address other than the owner")
	ErrInvalidDailyLimit    = errors.New("vault: daily limit must be positive")
	ErrInvalidRecipient     = errors.New("vault: recipient is not a valid address")
	ErrInvalidAmount        = errors.New("vault: amount must be positive")
	ErrUserCallRequired     = errors.New("vault: deposits must come straight from a user's MsgCall")
	ErrOnlyUgnotAccepted    = errors.New("vault: deposits must send ugnot and nothing else")
	ErrInsufficientBalance  = errors.New("vault: balance is too low")
	ErrDailyLimitExceeded   = errors.New("vault: amount is above what the daily limit allows; request a guardian-approved withdrawal")
	ErrWithdrawalNotFound   = errors.New("vault: no pending withdrawal with this id")
	ErrNotGuardian          = errors.New("vault: only the vault's guardian can approve")
	ErrNoRuleChangePending  = errors.New("vault: no rule change is pending")
	ErrRuleChangeMismatched = errors.New("vault: the pending rule change differs from the one approved")
)
