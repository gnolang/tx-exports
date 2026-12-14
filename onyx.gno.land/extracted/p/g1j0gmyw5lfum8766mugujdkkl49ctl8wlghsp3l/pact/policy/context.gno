// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import "time"

// KitVersion is the pure-package version string.
// Deploy scripts poll it with vm/qeval after GPAS enables the package.
func KitVersion() string { return "1" }

// Limits for lists, ledger buckets, and declarative specs.
const (
	MaxListSize      = 64
	MaxBucketsPerKey = 32
	MaxSpecDepth     = 8
	MaxChildren      = 16
	MaxSpecBytes     = 4096
)

// Party selects which Context field a rule matches.
const (
	PartyPayer    = "payer"
	PartyReceiver = "receiver"
	PartyEither   = "either"
	PartyRegistry = "registry"
)

// Context is the read-only input to a policy decision.
// Callers fill it. Rules must not retain the struct past the call.
type Context struct {
	RegistryID string
	Payer      address
	Receiver   address
	Amount     int64
	Denom      string
	Nonce      string
	Now        time.Time
	Height     int64
	Paused     bool
}

// Policy evaluates a payment. Evaluate is strictly read-only: it must not
// write the Ledger or any other state.
type Policy interface {
	Name() string
	Evaluate(ctx Context, l *Ledger) error
}

// Recorder updates usage counters after Evaluate has accepted the context.
// Commit calls Record only when Evaluate returns nil.
type Recorder interface {
	Record(ctx Context, l *Ledger)
}

// Commit evaluates p and, on success, records usage when p implements Recorder.
// A failed Evaluate does not record. Commit panics with the error text so a
// realm transaction reverts.
func Commit(p Policy, ctx Context, l *Ledger) {
	if p == nil {
		panic(ErrNilPolicy.Error())
	}
	if err := p.Evaluate(ctx, l); err != nil {
		panic(err.Error())
	}
	if r, ok := p.(Recorder); ok {
		r.Record(ctx, l)
	}
}

// IsCanonical reports whether p was constructed by this package.
// Spec.Compile returns only canonical values. Realms that accept a Policy
// from their own code can still check this before Commit.
func IsCanonical(p Policy) bool {
	switch p.(type) {
	case allowlist, denylist, amountLimit, spendingCap, rateLimit, timeWindow, pauseGuard, allPolicy, anyPolicy, notPolicy:
		return true
	default:
		return false
	}
}
