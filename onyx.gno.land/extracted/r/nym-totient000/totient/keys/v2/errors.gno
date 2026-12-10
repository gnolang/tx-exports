package keys

import "errors"

var (
	ErrUnknownKey  = errors.New("keys: unknown kid (rule 5)")
	ErrNotApproved = errors.New("keys: key lacks threshold approvals (rule 19)")
	ErrInDelay     = errors.New("keys: key is in its public delay (rule 19)")
	ErrVetoed      = errors.New("keys: key was vetoed (rule 19)")
	ErrRevoked     = errors.New("keys: key was revoked (rule 19)")
	ErrExpiredKey  = errors.New("keys: key expired (rule 19)")
	ErrPaused      = errors.New("keys: registry is paused by an attester (rule 19)")
)
