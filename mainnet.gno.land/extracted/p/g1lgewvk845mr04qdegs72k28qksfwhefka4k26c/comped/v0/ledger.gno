package comped

import (
	"time"

	"gno.land/p/nt/avl/v0"
)

// Grant is GNOT sent to a user for one call, open until the project confirms
// the call ran, the operator attests it, or it expires (a strike).
type Grant struct {
	ID       int64
	Identity string
	User     address
	Call     string
	Amount   int64
	Opened   time.Time
	Expires  time.Time
	// Closed is set when the covered call is confirmed or attested. A closed
	// grant stays in storage on purpose: Gno refunds freed storage to the
	// caller of the transaction that frees it, and a confirm runs in the
	// user's own transaction, so removing the record would hand the user the
	// sponsor's ledger deposit.
	Closed bool
}

func (g *Grant) open() bool { return g != nil && !g.Closed }

// IdentityState is what the ledger knows about one identity.
type IdentityState struct {
	WindowStart time.Time
	WindowSpend int64
	WindowCalls int
	TotalSpend  int64
	LastAt      time.Time
	Covered     int
	Strikes     int
	Open        *Grant
}

// Event is one line of the public history.
type Event struct {
	At       time.Time
	Height   int64
	Kind     string // covered, refused, confirmed, attested, expired, config, pause, ...
	Mode     string
	Identity string
	User     address
	Call     string
	Fee      int64
	Deposit  int64
	Code     Code
	Note     string
}

const historySize = 64

// Ledger keeps every counter the rules read. It holds no money.
type Ledger struct {
	identities *avl.Tree // identity -> *IdentityState
	users      *avl.Tree // address -> *userRec (addresses ever covered)
	blocked    *avl.Tree // identity or address -> true
	refusals   *avl.Tree // Code -> int

	ProjectWindowStart time.Time
	ProjectWindowSpend int64
	ProjectTotal       int64
	FeeSpent           int64
	DepositSpent       int64
	Covered            int
	Confirmed          int
	Attested           int
	Expired            int
	Refused            int

	breakerStart    time.Time
	breakerSpend    int64
	breakerRefusals int
	Tripped         bool
	TrippedAt       time.Time

	nextGrant int64
	history   []Event
	historyAt int
}

// NewLedger returns an empty ledger.
func NewLedger() *Ledger {
	return &Ledger{
		identities: avl.NewTree(),
		users:      avl.NewTree(),
		blocked:    avl.NewTree(),
		refusals:   avl.NewTree(),
	}
}

// Identity returns a copy of an identity's state with its window rolled
// forward to now. The second value is false for an identity never seen.
func (l *Ledger) Identity(id string, now time.Time, window time.Duration) (IdentityState, bool) {
	v := l.identities.Get(id)
	if v == nil {
		return IdentityState{}, false
	}
	st := *(v.(*IdentityState))
	if window > 0 && !now.Before(st.WindowStart.Add(window)) {
		st.WindowStart = now
		st.WindowSpend = 0
		st.WindowCalls = 0
	}
	return st, true
}

func (l *Ledger) identity(id string) *IdentityState {
	v := l.identities.Get(id)
	if v == nil {
		st := &IdentityState{}
		l.identities.Set(id, st)
		return st
	}
	return v.(*IdentityState)
}

// ProjectWindow returns the project's spend in the window that holds now.
func (l *Ledger) ProjectWindow(now time.Time, window time.Duration) int64 {
	if window > 0 && !now.Before(l.ProjectWindowStart.Add(window)) {
		return 0
	}
	return l.ProjectWindowSpend
}

// Seen reports whether an address was ever covered.
func (l *Ledger) Seen(user address) bool { return l.users.Has(user.String()) }

// userRec is one tree entry per covered address. The address's latest grant
// hangs off it, so opening a grant for a known address adds no tree node:
// every node costs the sponsor about 2,000 bytes of storage deposit.
type userRec struct {
	Identity string
	Grant    *Grant
}

func (l *Ledger) user(a address) *userRec {
	v := l.users.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*userRec)
}

// UniqueIdentities is the number of identities ever covered or refused.
func (l *Ledger) UniqueIdentities() int { return l.identities.Size() }

// UniqueUsers is the number of addresses ever covered.
func (l *Ledger) UniqueUsers() int { return l.users.Size() }

// OpenGrant returns the open grant for an address, if any.
func (l *Ledger) OpenGrant(user address) *Grant {
	r := l.user(user)
	if r == nil || !r.Grant.open() {
		return nil
	}
	return r.Grant
}

// OpenGrants is the number of grants not yet confirmed, attested or expired.
// It is worked out from counters that only go up, so closing a grant never
// shrinks storage in the user's transaction.
func (l *Ledger) OpenGrants() int {
	return int(l.nextGrant) - l.Confirmed - l.Attested - l.Expired
}

// Strikes returns an identity's strikes, counting an open grant that has
// already expired (it becomes a strike at the next sweep).
func (l *Ledger) Strikes(id string, now time.Time) int {
	v := l.identities.Get(id)
	if v == nil {
		return 0
	}
	st := v.(*IdentityState)
	n := st.Strikes
	if st.Open.open() && !now.Before(st.Open.Expires) {
		n++
	}
	return n
}

// HasLiveGrant reports whether an identity has an open grant not yet expired.
func (l *Ledger) HasLiveGrant(id string, now time.Time) bool {
	v := l.identities.Get(id)
	if v == nil {
		return false
	}
	st := v.(*IdentityState)
	return st.Open.open() && now.Before(st.Open.Expires)
}

// Sweep turns an identity's expired open grant into a strike.
func (l *Ledger) Sweep(id string, now time.Time, height int64) {
	v := l.identities.Get(id)
	if v == nil {
		return
	}
	st := v.(*IdentityState)
	if !st.Open.open() || now.Before(st.Open.Expires) {
		return
	}
	g := st.Open
	st.Open = nil
	st.Strikes++
	if r := l.user(g.User); r != nil && r.Grant == g {
		r.Grant = nil
	}
	l.Expired++
	l.log(Event{At: now, Height: height, Kind: "expired", Mode: "grant", Identity: id, User: g.User, Call: g.Call, Fee: g.Amount, Note: "unused grant, strike " + itoa(int64(st.Strikes))})
}

// IsBlocked reports whether an identity or address is blocked.
func (l *Ledger) IsBlocked(key string) bool { return l.blocked.Has(key) }

// Block cuts off an identity or an address.
func (l *Ledger) Block(key string) { l.blocked.Set(key, true) }

// Unblock lifts a block.
func (l *Ledger) Unblock(key string) { l.blocked.Remove(key) }

// RefusalCount returns how many requests were refused with code.
func (l *Ledger) RefusalCount(code Code) int {
	v := l.refusals.Get(string(code))
	if v == nil {
		return 0
	}
	return v.(int)
}

// IterateRefusals calls fn for each refusal code with its count.
func (l *Ledger) IterateRefusals(fn func(code Code, n int)) {
	l.refusals.Iterate("", "", func(k string, v any) bool {
		fn(Code(k), v.(int))
		return false
	})
}

// breakerRoll starts a new breaker period when the current one is over.
func (l *Ledger) breakerRoll(now time.Time, b Breaker) {
	if b.Period > 0 && !now.Before(l.breakerStart.Add(b.Period)) {
		l.breakerStart = now
		l.breakerSpend = 0
		l.breakerRefusals = 0
	}
}

func (l *Ledger) breakerCheck(now time.Time, height int64, b Breaker) {
	if l.Tripped {
		return
	}
	if (b.MaxSpend > 0 && l.breakerSpend > b.MaxSpend) || (b.MaxRefusals > 0 && l.breakerRefusals > b.MaxRefusals) {
		l.Tripped = true
		l.TrippedAt = now
		l.log(Event{At: now, Height: height, Kind: "breaker", Note: "spend " + itoa(l.breakerSpend) + ", refusals " + itoa(int64(l.breakerRefusals)) + " in period"})
	}
}

// BreakerWouldTrip reports whether spending amount now would open the breaker.
func (l *Ledger) BreakerWouldTrip(now time.Time, b Breaker, amount int64) bool {
	if b.MaxSpend <= 0 {
		return false
	}
	spend := l.breakerSpend
	if b.Period > 0 && !now.Before(l.breakerStart.Add(b.Period)) {
		spend = 0
	}
	return spend+amount > b.MaxSpend
}

// ResetBreaker closes the breaker (owner only, in the realm).
func (l *Ledger) ResetBreaker(now time.Time, height int64) {
	l.Tripped = false
	l.breakerStart = now
	l.breakerSpend = 0
	l.breakerRefusals = 0
	l.log(Event{At: now, Height: height, Kind: "breaker_reset"})
}

// RecordCovered writes a covered request. fee and deposit are its parts.
func (l *Ledger) RecordCovered(req Request, cfg Config, fee, deposit int64) *Grant {
	now := req.Now
	amount := fee + deposit
	st := l.identity(req.Identity)
	if cfg.Window > 0 && !now.Before(st.WindowStart.Add(cfg.Window)) {
		st.WindowStart = now
		st.WindowSpend = 0
		st.WindowCalls = 0
	}
	st.WindowSpend += amount
	st.WindowCalls++
	st.TotalSpend += amount
	st.LastAt = now
	st.Covered++

	if cfg.Window > 0 && !now.Before(l.ProjectWindowStart.Add(cfg.Window)) {
		l.ProjectWindowStart = now
		l.ProjectWindowSpend = 0
	}
	l.ProjectWindowSpend += amount
	l.ProjectTotal += amount
	l.FeeSpent += fee
	l.DepositSpent += deposit
	l.Covered++
	rec := l.user(req.User)
	if rec == nil {
		rec = &userRec{Identity: req.Identity}
		l.users.Set(req.User.String(), rec)
	}
	rec.Identity = req.Identity

	l.breakerRoll(now, cfg.Breaker)
	l.breakerSpend += amount
	l.breakerCheck(now, req.Height, cfg.Breaker)

	var g *Grant
	if req.Mode == ModeGrant {
		l.nextGrant++
		g = &Grant{
			ID: l.nextGrant, Identity: req.Identity, User: req.User, Call: req.Call.Key(),
			Amount: amount, Opened: now, Expires: now.Add(cfg.GrantTTL),
		}
		if cfg.GrantTTL <= 0 {
			g.Expires = now.Add(24 * time.Hour)
		}
		st.Open = g
		rec.Grant = g
	}
	l.log(Event{At: now, Height: req.Height, Kind: "covered", Mode: req.Mode.String(), Identity: req.Identity, User: req.User, Call: req.Call.Key(), Fee: fee, Deposit: deposit})
	return g
}

// RecordRefused writes a refused request.
func (l *Ledger) RecordRefused(req Request, cfg Config, r *Refusal) {
	n := l.RefusalCount(r.Code)
	l.refusals.Set(string(r.Code), n+1)
	l.Refused++
	if req.Identity != "" && !l.identities.Has(req.Identity) {
		l.identities.Set(req.Identity, &IdentityState{})
	}
	l.breakerRoll(req.Now, cfg.Breaker)
	l.breakerRefusals++
	l.breakerCheck(req.Now, req.Height, cfg.Breaker)
	l.log(Event{At: req.Now, Height: req.Height, Kind: "refused", Mode: req.Mode.String(), Identity: req.Identity, User: req.User, Call: req.Call.Key(), Code: r.Code, Note: r.Detail})
}

// CloseGrant closes a user's open grant as confirmed (by the project's realm)
// or attested (by the operator). It returns false when there is none.
func (l *Ledger) CloseGrant(user address, attested bool, now time.Time, height int64, note string) bool {
	g := l.OpenGrant(user)
	if g == nil {
		return false
	}
	// Nothing is removed or shortened here (see Grant.Closed): the flag is
	// set and a counter goes up.
	g.Closed = true
	if attested {
		l.Attested++
		// Attest is sent by the operator, so a history write (which may
		// overwrite an older event) refunds no one but the operator.
		l.log(Event{At: now, Height: height, Kind: "attested", Mode: "grant", Identity: g.Identity, User: user, Call: g.Call, Note: note})
	} else {
		l.Confirmed++
	}
	return true
}

// Note writes a non-spend event (config change, pause, withdraw, ...).
func (l *Ledger) Note(now time.Time, height int64, kind, note string) {
	l.log(Event{At: now, Height: height, Kind: kind, Note: note})
}

func (l *Ledger) log(e Event) {
	if len(l.history) < historySize {
		l.history = append(l.history, e)
		return
	}
	l.history[l.historyAt] = e
	l.historyAt = (l.historyAt + 1) % historySize
}

// History returns up to n recent events, newest first.
func (l *Ledger) History(n int) []Event {
	total := len(l.history)
	if n > total {
		n = total
	}
	out := make([]Event, 0, n)
	// the newest event is just before historyAt when the ring is full
	newest := total - 1
	if total == historySize {
		newest = (l.historyAt - 1 + historySize) % historySize
	}
	for i := 0; i < n; i++ {
		out = append(out, l.history[(newest-i+historySize)%historySize])
	}
	return out
}
