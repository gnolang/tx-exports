// SPDX-License-Identifier: GPL-3.0-or-later

package policy

import (
	"strings"
	"time"
)

func subject(party string, ctx Context) (string, error) {
	switch party {
	case PartyPayer:
		s := ctx.Payer.String()
		if s == "" {
			return "", ErrParty
		}
		return s, nil
	case PartyReceiver:
		s := ctx.Receiver.String()
		if s == "" {
			return "", ErrParty
		}
		return s, nil
	case PartyRegistry:
		if ctx.RegistryID == "" {
			return "", ErrParty
		}
		return ctx.RegistryID, nil
	default:
		return "", ErrParty
	}
}

func bucketOf(now time.Time, bucketSec int64) (int64, error) {
	if bucketSec <= 0 {
		return 0, ErrBadCap
	}
	sec := now.Unix()
	if sec < 0 {
		return 0, ErrTime
	}
	return sec / bucketSec, nil
}

func copyAddrs(in []address) ([]address, error) {
	if len(in) == 0 {
		return nil, ErrEmptyList
	}
	if len(in) > MaxListSize {
		return nil, ErrListSize
	}
	out := make([]address, len(in))
	seen := make(map[string]bool, len(in))
	for i, a := range in {
		s := a.String()
		if !validAddress(s) {
			return nil, ErrBadAddress
		}
		if seen[s] {
			return nil, ErrDupAddress
		}
		seen[s] = true
		out[i] = a
	}
	return out, nil
}

func validAddress(s string) bool {
	if len(s) < 12 || len(s) > 90 {
		return false
	}
	if !strings.HasPrefix(s, "g1") {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') {
			continue
		}
		return false
	}
	return true
}

func validDenom(s string) bool {
	if len(s) < 1 || len(s) > 16 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 'a' || c > 'z' {
			if i == 0 || c < '0' || c > '9' {
				return false
			}
		}
	}
	return true
}

func containsAddr(list []address, a address) bool {
	for _, x := range list {
		if x == a {
			return true
		}
	}
	return false
}

func matchParty(party string, list []address, ctx Context) (bool, error) {
	switch party {
	case PartyPayer:
		return containsAddr(list, ctx.Payer), nil
	case PartyReceiver:
		return containsAddr(list, ctx.Receiver), nil
	case PartyEither:
		return containsAddr(list, ctx.Payer) || containsAddr(list, ctx.Receiver), nil
	default:
		return false, ErrParty
	}
}

type allowlist struct {
	name  string
	party string
	addrs []address
}

// NewAllowlist rejects the payment unless the selected party is listed.
// party is PartyPayer, PartyReceiver, or PartyEither. The list is copied.
func NewAllowlist(name, party string, addrs []address) (Policy, error) {
	cp, err := copyAddrs(addrs)
	if err != nil {
		return nil, err
	}
	if party != PartyPayer && party != PartyReceiver && party != PartyEither {
		return nil, ErrParty
	}
	if name == "" {
		name = "allowlist"
	}
	return allowlist{name: name, party: party, addrs: cp}, nil
}

func (a allowlist) Name() string { return a.name }

func (a allowlist) Evaluate(ctx Context, _ *Ledger) error {
	ok, err := matchParty(a.party, a.addrs, ctx)
	if err != nil {
		return err
	}
	if !ok {
		return ErrAllow
	}
	return nil
}

type denylist struct {
	name  string
	party string
	addrs []address
}

// NewDenylist rejects the payment when the selected party is listed.
func NewDenylist(name, party string, addrs []address) (Policy, error) {
	cp, err := copyAddrs(addrs)
	if err != nil {
		return nil, err
	}
	if party != PartyPayer && party != PartyReceiver && party != PartyEither {
		return nil, ErrParty
	}
	if name == "" {
		name = "denylist"
	}
	return denylist{name: name, party: party, addrs: cp}, nil
}

func (d denylist) Name() string { return d.name }

func (d denylist) Evaluate(ctx Context, _ *Ledger) error {
	ok, err := matchParty(d.party, d.addrs, ctx)
	if err != nil {
		return err
	}
	if ok {
		return ErrDeny
	}
	return nil
}

type amountLimit struct {
	name  string
	denom string
	min   int64
	max   int64
}

// NewAmountLimit bounds one payment of denom to [min, max] inclusive.
func NewAmountLimit(name, denom string, minAmt, maxAmt int64) (Policy, error) {
	if !validDenom(denom) {
		return nil, ErrBadDenom
	}
	if minAmt < 1 || maxAmt < minAmt {
		return nil, ErrBadLimit
	}
	if name == "" {
		name = "amount"
	}
	return amountLimit{name: name, denom: denom, min: minAmt, max: maxAmt}, nil
}

func (a amountLimit) Name() string { return a.name }

func (a amountLimit) Evaluate(ctx Context, _ *Ledger) error {
	if ctx.Denom != a.denom {
		return ErrDenom
	}
	if ctx.Amount < a.min {
		return ErrAmountMin
	}
	if ctx.Amount > a.max {
		return ErrAmountMax
	}
	return nil
}

type spendingCap struct {
	name      string
	denom     string
	party     string
	cap       int64
	bucketSec int64
	window    int64
}

// NewSpendingCap limits the sum of amounts inside a fixed-bucket window.
// window is the number of buckets, including the current one.
// bucketSec is the width of each bucket in unix seconds.
func NewSpendingCap(name, denom, party string, capAmt, bucketSec, window int64) (Policy, error) {
	if !validDenom(denom) {
		return nil, ErrBadDenom
	}
	if party != PartyPayer && party != PartyReceiver && party != PartyRegistry {
		return nil, ErrParty
	}
	if capAmt < 1 || bucketSec < 1 || window < 1 || window > MaxBucketsPerKey {
		return nil, ErrBadCap
	}
	if name == "" {
		name = "spend"
	}
	return spendingCap{
		name: name, denom: denom, party: party,
		cap: capAmt, bucketSec: bucketSec, window: window,
	}, nil
}

func (s spendingCap) Name() string { return s.name }

func (s spendingCap) key(ctx Context) (string, error) {
	who, err := subject(s.party, ctx)
	if err != nil {
		return "", err
	}
	return s.name + "|" + ctx.RegistryID + "|" + who + "|" + s.denom, nil
}

func (s spendingCap) span(ctx Context) (key string, from, to int64, err error) {
	bkt, err := bucketOf(ctx.Now, s.bucketSec)
	if err != nil {
		return "", 0, 0, err
	}
	key, err = s.key(ctx)
	if err != nil {
		return "", 0, 0, err
	}
	delta := s.window - 1
	if bkt >= delta {
		return key, bkt - delta, bkt, nil
	}
	return key, 0, bkt, nil
}

func (s spendingCap) Evaluate(ctx Context, l *Ledger) error {
	if ctx.Denom != s.denom {
		return ErrDenom
	}
	if ctx.Amount < 1 {
		return ErrAmount
	}
	key, from, to, err := s.span(ctx)
	if err != nil {
		return err
	}
	spent, _, err := l.Sum(key, from, to)
	if err != nil {
		return err
	}
	next, err := add64(spent, ctx.Amount)
	if err != nil {
		return err
	}
	if next > s.cap {
		return ErrCap
	}
	return nil
}

func (s spendingCap) Record(ctx Context, l *Ledger) {
	key, _, to, err := s.span(ctx)
	if err != nil {
		panic(err.Error())
	}
	if err := l.Add(key, to, ctx.Amount, 0); err != nil {
		panic(err.Error())
	}
}

type rateLimit struct {
	name      string
	party     string
	max       int64
	bucketSec int64
}

// NewRateLimit allows at most max transactions in the current time bucket.
func NewRateLimit(name, party string, maxN, bucketSec int64) (Policy, error) {
	if party != PartyPayer && party != PartyReceiver && party != PartyRegistry {
		return nil, ErrParty
	}
	if maxN < 1 || bucketSec < 1 {
		return nil, ErrBadRate
	}
	if name == "" {
		name = "rate"
	}
	return rateLimit{name: name, party: party, max: maxN, bucketSec: bucketSec}, nil
}

func (r rateLimit) Name() string { return r.name }

func (r rateLimit) key(ctx Context) (string, error) {
	who, err := subject(r.party, ctx)
	if err != nil {
		return "", err
	}
	return r.name + "|" + ctx.RegistryID + "|" + who, nil
}

func (r rateLimit) place(ctx Context) (key string, bucket int64, err error) {
	bucket, err = bucketOf(ctx.Now, r.bucketSec)
	if err != nil {
		return "", 0, err
	}
	key, err = r.key(ctx)
	if err != nil {
		return "", 0, err
	}
	return key, bucket, nil
}

func (r rateLimit) Evaluate(ctx Context, l *Ledger) error {
	key, bucket, err := r.place(ctx)
	if err != nil {
		return err
	}
	if l.CountAt(key, bucket) >= r.max {
		return ErrRate
	}
	return nil
}

func (r rateLimit) Record(ctx Context, l *Ledger) {
	key, bucket, err := r.place(ctx)
	if err != nil {
		panic(err.Error())
	}
	if err := l.Add(key, bucket, 0, 1); err != nil {
		panic(err.Error())
	}
}

type timeWindow struct {
	name  string
	start time.Time
	end   time.Time
	hasLo bool
	hasHi bool
}

// NewTimeWindow accepts Now in [start, end). A zero time disables that bound.
// At least one bound is required. When both are set, end must be after start.
func NewTimeWindow(name string, start, end time.Time) (Policy, error) {
	hasLo := !start.IsZero()
	hasHi := !end.IsZero()
	if !hasLo && !hasHi {
		return nil, ErrBadWindow
	}
	if hasLo && hasHi && !end.After(start) {
		return nil, ErrBadWindow
	}
	if name == "" {
		name = "window"
	}
	return timeWindow{name: name, start: start, end: end, hasLo: hasLo, hasHi: hasHi}, nil
}

func (w timeWindow) Name() string { return w.name }

func (w timeWindow) Evaluate(ctx Context, _ *Ledger) error {
	if w.hasLo && ctx.Now.Before(w.start) {
		return ErrWindow
	}
	if w.hasHi && !ctx.Now.Before(w.end) {
		return ErrWindow
	}
	return nil
}

type pauseGuard struct{}

// NewPauseGuard rejects the context when Paused is true.
func NewPauseGuard() Policy { return pauseGuard{} }

func (pauseGuard) Name() string { return "pause" }

func (pauseGuard) Evaluate(ctx Context, _ *Ledger) error {
	if ctx.Paused {
		return ErrPaused
	}
	return nil
}

type allPolicy struct {
	ps []Policy
}

// All requires every child to accept. Record runs every recording child,
// and only after every child has accepted.
func All(ps ...Policy) Policy {
	if len(ps) == 0 {
		panic(ErrEmptyAll.Error())
	}
	cp := make([]Policy, len(ps))
	for i, p := range ps {
		if p == nil {
			panic(ErrNilPolicy.Error())
		}
		cp[i] = p
	}
	return allPolicy{ps: cp}
}

func (a allPolicy) Name() string { return "all" }

func (a allPolicy) Evaluate(ctx Context, l *Ledger) error {
	for _, p := range a.ps {
		if err := p.Evaluate(ctx, l); err != nil {
			return err
		}
	}
	return nil
}

func (a allPolicy) Record(ctx Context, l *Ledger) {
	for _, p := range a.ps {
		if r, ok := p.(Recorder); ok {
			r.Record(ctx, l)
		}
	}
}

type anyPolicy struct {
	ps []Policy
}

// Any accepts when one child accepts. Record writes only that child,
// the first one in declaration order whose Evaluate returns nil.
func Any(ps ...Policy) Policy {
	if len(ps) == 0 {
		panic(ErrEmptyAny.Error())
	}
	cp := make([]Policy, len(ps))
	for i, p := range ps {
		if p == nil {
			panic(ErrNilPolicy.Error())
		}
		cp[i] = p
	}
	return anyPolicy{ps: cp}
}

func (a anyPolicy) Name() string { return "any" }

func (a anyPolicy) Evaluate(ctx Context, l *Ledger) error {
	var last error
	for _, p := range a.ps {
		err := p.Evaluate(ctx, l)
		if err == nil {
			return nil
		}
		last = err
	}
	if last == nil {
		return ErrEmptyAny
	}
	return last
}

func (a anyPolicy) Record(ctx Context, l *Ledger) {
	for _, p := range a.ps {
		if err := p.Evaluate(ctx, l); err != nil {
			continue
		}
		if r, ok := p.(Recorder); ok {
			r.Record(ctx, l)
		}
		return
	}
}

type notPolicy struct {
	p Policy
}

// Not accepts when the inner policy rejects. It does not record inner usage.
func Not(p Policy) Policy {
	if p == nil {
		panic(ErrNilPolicy.Error())
	}
	return notPolicy{p: p}
}

func (n notPolicy) Name() string { return "not(" + n.p.Name() + ")" }

func (n notPolicy) Evaluate(ctx Context, l *Ledger) error {
	if err := n.p.Evaluate(ctx, l); err != nil {
		return nil
	}
	return ErrNotRejected
}

var (
	_ Policy   = allowlist{}
	_ Policy   = denylist{}
	_ Policy   = amountLimit{}
	_ Policy   = spendingCap{}
	_ Policy   = rateLimit{}
	_ Policy   = timeWindow{}
	_ Policy   = pauseGuard{}
	_ Policy   = allPolicy{}
	_ Policy   = anyPolicy{}
	_ Policy   = notPolicy{}
	_ Recorder = spendingCap{}
	_ Recorder = rateLimit{}
	_ Recorder = allPolicy{}
	_ Recorder = anyPolicy{}
)
