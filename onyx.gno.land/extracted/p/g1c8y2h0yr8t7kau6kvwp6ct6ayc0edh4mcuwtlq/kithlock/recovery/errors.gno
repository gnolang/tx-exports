package recovery

import "errors"

var (
	ErrInvalidOwner          = errors.New("recovery: invalid owner address")
	ErrInvalidGuardian       = errors.New("recovery: invalid guardian address")
	ErrOwnerAsGuardian       = errors.New("recovery: owner cannot be a guardian")
	ErrDuplicateGuardian     = errors.New("recovery: duplicate guardian address")
	ErrInvalidThreshold      = errors.New("recovery: threshold must be between 1 and guardian count")
	ErrInvalidTimelock       = errors.New("recovery: timelock blocks must be >= 0")
	ErrUnauthorized          = errors.New("recovery: unauthorized caller")
	ErrNotGuardian           = errors.New("recovery: caller is not a guardian")
	ErrRecoveryAlreadyActive = errors.New("recovery: a recovery proposal is already active")
	ErrNoActiveRecovery      = errors.New("recovery: no active recovery proposal")
	ErrAlreadyApproved       = errors.New("recovery: guardian already approved this recovery")
	ErrSameOwner             = errors.New("recovery: proposed owner is already the current owner")
	ErrThresholdNotMet       = errors.New("recovery: approval threshold not yet reached")
	ErrTimelockNotElapsed    = errors.New("recovery: timelock period has not elapsed yet")
	ErrRecoveryActiveLocked  = errors.New("recovery: cannot modify guardians while recovery is active")
	ErrCannotRemoveGuardian  = errors.New("recovery: removing guardian would violate threshold")
)
