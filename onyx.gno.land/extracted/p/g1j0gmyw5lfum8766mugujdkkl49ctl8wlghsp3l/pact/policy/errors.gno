// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import "errors"

// Sentinel errors returned by Evaluate and Compile.
// Realms should panic with the error text so the transaction reverts.
var (
	ErrPaused      = errors.New("policy: paused")
	ErrAllow       = errors.New("policy: allowlist miss")
	ErrDeny        = errors.New("policy: denylist hit")
	ErrDenom       = errors.New("policy: denom mismatch")
	ErrAmountMin   = errors.New("policy: amount below min")
	ErrAmountMax   = errors.New("policy: amount above max")
	ErrAmount      = errors.New("policy: amount must be positive")
	ErrCap         = errors.New("policy: spending cap exceeded")
	ErrRate        = errors.New("policy: rate limit exceeded")
	ErrWindow      = errors.New("policy: outside time window")
	ErrTime        = errors.New("policy: time before unix epoch")
	ErrOverflow    = errors.New("policy: int64 overflow")
	ErrNegative    = errors.New("policy: negative value")
	ErrNilLedger   = errors.New("policy: nil ledger")
	ErrNilPolicy   = errors.New("policy: nil policy")
	ErrEmptyAll    = errors.New("policy: all requires children")
	ErrEmptyAny    = errors.New("policy: any requires children")
	ErrNotRejected = errors.New("policy: not: inner passed")
	ErrParty       = errors.New("policy: bad party")
	ErrListSize    = errors.New("policy: address list exceeds cap")
	ErrEmptyList   = errors.New("policy: address list is empty")
	ErrBadAddress  = errors.New("policy: bad address")
	ErrDupAddress  = errors.New("policy: duplicate address")
	ErrBadDenom    = errors.New("policy: bad denom")
	ErrBadLimit    = errors.New("policy: bad amount limit")
	ErrBadCap      = errors.New("policy: bad spending cap")
	ErrBadRate     = errors.New("policy: bad rate limit")
	ErrBadWindow   = errors.New("policy: bad time window")
	ErrUnknownOp   = errors.New("policy: unknown spec op")
	ErrSpecSize    = errors.New("policy: spec exceeds size cap")
	ErrSpecDepth   = errors.New("policy: spec exceeds depth cap")
	ErrSpecChild   = errors.New("policy: spec children invalid")
	ErrSpecSyntax  = errors.New("policy: spec syntax")
	ErrSpecField   = errors.New("policy: spec field")
)

func add64(a, b int64) (int64, error) {
	if a < 0 || b < 0 {
		return 0, ErrNegative
	}
	if b > 0 && a > maxInt64-b {
		return 0, ErrOverflow
	}
	return a + b, nil
}

// maxInt64 is declared locally so this file does not depend on the math
// package just for one bound. It matches math.MaxInt64.
const maxInt64 int64 = 1<<63 - 1
