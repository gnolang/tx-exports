// Package guard lets a realm add session-aware rules the chain does not enforce (PRD §7.2).
//
// A session's SpendLimit is enforced by the bank keeper, so it caps native coins only.
// GRC20 balances are entries inside realms, so nothing caps what a session moves there.
// Budget is that cap. MasterOnly, DenyWildcard and RequireScopedTo let a realm refuse
// sessions for sensitive actions or broad grants. Every check passes for master keys, so
// importing guard never breaks a realm's existing users (PRD D10).
//
// Budget and RateLimit are values the importing realm keeps in its own state: a p/ package
// holds no state. Every panic message starts with "proctor/guard:" so wallets and the SDK
// can recognise it.
//
// Each public function reads the session from the chain and the time from the block, then
// calls an unexported twin that takes both as parameters. gno test cannot fake a session
// (checked 2026-12-11), so the tests drive the twins directly; the chain path is covered by
// scripts/chain/e2e.ts on Onyx.
package guard

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp/proctor/scope/v1"
	"gno.land/p/nt/avl/v0"
)

// Panic messages. The SDK matches on these, so changing one is a version bump.
const (
	ErrMasterOnly     = "proctor/guard: only the master key can do this, not a session"
	ErrBroadSession   = "proctor/guard: this realm does not accept sessions allowed *, vm/exec or vm/run"
	ErrNotScoped      = "proctor/guard: the session is not scoped to "
	ErrBudgetExceeded = "proctor/guard: session budget exceeded"
	ErrRateLimited    = "proctor/guard: rate limit reached"
	ErrNegative       = "proctor/guard: amount must not be negative"
	ErrBadLimit       = "proctor/guard: limit must be positive"
	ErrBadPeriod      = "proctor/guard: period must not be negative"
)

// Session describes who signed the current transaction.
type Session struct {
	Active     bool     // true when signed by a session key
	Key        address  // the session key's address; empty when !Active
	Master     address  // the account the session acts for (the signer when !Active)
	ExpiresAt  int64    // unix seconds, 0 = never
	AllowPaths []string // the session's allow-path entries, as stored on chain
}

// Current reads the signer of the current transaction from the chain.
func Current() Session {
	key, expiresAt, paths, isSession := runtime.GetSessionInfo()
	// For a session-signed transaction the origin is the master account (ADR-001).
	s := Session{Active: isSession, Master: unsafe.OriginCaller()}
	if isSession {
		s.Key = key
		s.ExpiresAt = expiresAt
		s.AllowPaths = paths
	}
	return s
}

func now() int64 { return time.Now().Unix() }

// MasterOnly panics unless the master key signed the transaction. Use it on withdrawals,
// ownership changes and settings.
func MasterOnly() { masterOnly(Current()) }

func masterOnly(s Session) {
	if s.Active {
		panic(ErrMasterOnly)
	}
}

// DenyWildcard panics if a session allowed "*", a bare "vm/exec" or "vm/run" signed the
// transaction. Use it when a realm only wants sessions made for it. An entry guard cannot
// read counts as broad (fail closed).
func DenyWildcard() { denyWildcard(Current()) }

func denyWildcard(s Session) {
	if !s.Active {
		return
	}
	for _, raw := range s.AllowPaths {
		e, err := scope.Parse(raw)
		if err != nil || isBroad(e) {
			panic(ErrBroadSession)
		}
	}
}

func isBroad(e scope.Entry) bool {
	return e.Kind == scope.Wildcard || e.Kind == scope.Run || (e.Kind == scope.Exec && e.Path == "")
}

// RequireScopedTo panics unless the session's allow-paths name realmPath, or a parent of
// it, in an explicit "vm/exec:<path>" entry. A broad session fails it. Masters always pass.
func RequireScopedTo(realmPath string) { requireScopedTo(Current(), realmPath) }

func requireScopedTo(s Session, realmPath string) {
	if !s.Active {
		return
	}
	for _, raw := range s.AllowPaths {
		e, err := scope.Parse(raw)
		if err != nil || e.Kind != scope.Exec || e.Path == "" {
			continue
		}
		if realmPath == e.Path || strings.HasPrefix(realmPath, e.Path+"/") {
			return
		}
	}
	panic(ErrNotScoped + realmPath)
}

// window is one session's usage within its current period.
type window struct {
	used  int64
	start int64
}

// load returns the usage in force at time t: zero once a period has passed. Periods are
// fixed windows that start at the first use, like the chain's SpendReset.
func load(tree *avl.Tree, key string, period, t int64) (used, start int64, fresh bool) {
	v := tree.Get(key)
	if v == nil {
		return 0, 0, true
	}
	w := v.(*window)
	if period > 0 && t >= w.start+period {
		return 0, 0, true
	}
	return w.used, w.start, false
}

func usageKey(sessionKey address, asset string) string {
	return sessionKey.String() + "|" + asset
}

// Budget caps what one session can spend of a non-native asset, such as a GRC20 token,
// per period. Native GNOT is already capped by the chain.
type Budget struct {
	limit  int64
	period int64     // seconds, 0 = lifetime
	spent  *avl.Tree // sessionKey|asset -> *window
}

// NewBudget makes a budget of limit units per periodSeconds (0 = for the session's lifetime).
func NewBudget(limit int64, periodSeconds int64) *Budget {
	if limit <= 0 {
		panic(ErrBadLimit)
	}
	if periodSeconds < 0 {
		panic(ErrBadPeriod)
	}
	return &Budget{limit: limit, period: periodSeconds, spent: avl.NewTree()}
}

// Limit is the budget per period.
func (b *Budget) Limit() int64 { return b.limit }

// Period is the period length in seconds, 0 for a lifetime budget.
func (b *Budget) Period() int64 { return b.period }

// Spend records amount of asset against the current session, or panics with
// ErrBudgetExceeded if that would go over the limit. It does nothing for masters.
// Call it before moving the tokens, so a panic leaves nothing half done.
func (b *Budget) Spend(asset string, amount int64) { b.spend(Current(), now(), asset, amount) }

func (b *Budget) spend(s Session, t int64, asset string, amount int64) {
	if !s.Active {
		return
	}
	if amount < 0 {
		panic(ErrNegative)
	}
	key := usageKey(s.Key, asset)
	used, start, fresh := load(b.spent, key, b.period, t)
	if amount > b.limit-used {
		panic(ErrBudgetExceeded)
	}
	if fresh {
		start = t
	}
	b.spent.Set(key, &window{used: used + amount, start: start})
}

// Remaining is what sessionKey can still spend of asset in the current period.
func (b *Budget) Remaining(sessionKey address, asset string) int64 {
	return b.remaining(sessionKey, asset, now())
}

func (b *Budget) remaining(sessionKey address, asset string, t int64) int64 {
	used, _, _ := load(b.spent, usageKey(sessionKey, asset), b.period, t)
	return b.limit - used
}

// Used is what sessionKey has spent of asset this period, and when the period started
// (0 if nothing has been spent in the current period).
func (b *Budget) Used(sessionKey address, asset string) (used int64, periodStart int64) {
	return b.used(sessionKey, asset, now())
}

func (b *Budget) used(sessionKey address, asset string, t int64) (int64, int64) {
	used, start, _ := load(b.spent, usageKey(sessionKey, asset), b.period, t)
	return used, start
}

// RateLimit caps how many times one session can act per window.
type RateLimit struct {
	limit  int64
	window int64     // seconds, 0 = lifetime
	hits   *avl.Tree // sessionKey -> *window
}

// NewRateLimit allows maxActions per session per windowSeconds (0 = for its lifetime).
func NewRateLimit(maxActions int, windowSeconds int64) *RateLimit {
	if maxActions <= 0 {
		panic(ErrBadLimit)
	}
	if windowSeconds < 0 {
		panic(ErrBadPeriod)
	}
	return &RateLimit{limit: int64(maxActions), window: windowSeconds, hits: avl.NewTree()}
}

// Hit counts one action for the current session, or panics with ErrRateLimited when the
// window is full. It does nothing for masters.
func (r *RateLimit) Hit() { r.hit(Current(), now()) }

func (r *RateLimit) hit(s Session, t int64) {
	if !s.Active {
		return
	}
	key := s.Key.String()
	count, start, fresh := load(r.hits, key, r.window, t)
	if count >= r.limit {
		panic(ErrRateLimited)
	}
	if fresh {
		start = t
	}
	r.hits.Set(key, &window{used: count + 1, start: start})
}

// Left is how many actions sessionKey has left in the current window.
func (r *RateLimit) Left(sessionKey address) int { return r.left(sessionKey, now()) }

func (r *RateLimit) left(sessionKey address, t int64) int {
	count, _, _ := load(r.hits, sessionKey.String(), r.window, t)
	return int(r.limit - count)
}
