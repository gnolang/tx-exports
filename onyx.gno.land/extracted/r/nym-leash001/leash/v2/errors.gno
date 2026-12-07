package leash

import "errors"

// Each message starts with its code, which web/src/server/chain/errors.ts matches. Add codes, never rename.
var (
	// Spend checks, in the order Spend runs them.
	ErrNoAllowance  = errors.New("ErrNoAllowance: no allowance for this agent and token")
	ErrExpired      = errors.New("ErrExpired: allowance has expired")
	ErrDeadline     = errors.New("ErrDeadline: transaction deadline has passed")
	ErrRecipient    = errors.New("ErrRecipient: recipient is not on the allowlist")
	ErrOverTxCap    = errors.New("ErrOverTxCap: amount is over the per-transfer cap")
	ErrOverLimit    = errors.New("ErrOverLimit: amount is over the per-period limit")
	ErrInsufficient = errors.New("ErrInsufficient: owner balance does not cover the amount")

	ErrInvalidAmount     = errors.New("ErrInvalidAmount: amount must be positive")
	ErrInvalidPeriod     = errors.New("ErrInvalidPeriod: period must be positive")
	ErrNotOwner          = errors.New("ErrNotOwner: caller does not own this agent")
	ErrAgentTaken        = errors.New("ErrAgentTaken: agent address belongs to another owner")
	ErrUnknownToken      = errors.New("ErrUnknownToken: token is not supported by this vault")
	ErrNotUser           = errors.New("ErrNotUser: must be called directly by a user account")
	ErrBadDenom          = errors.New("ErrBadDenom: only ugnot can be deposited")
	ErrTooManyRecipients = errors.New("ErrTooManyRecipients: recipient allowlist is too long")
	ErrOverflow          = errors.New("ErrOverflow: balance would overflow int64")
	ErrInvalidAddress    = errors.New("ErrInvalidAddress: not a valid address")
)
