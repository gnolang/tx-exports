// Package tab lets you open a bar tab for your AI agent.
//
// You put GNOT on a tab and hand the tab, not your wallet, to an agent.
// The agent can only spend through Pay, and every Pay goes through the
// rules in rules.gno: a per-payment cap, a rolling 24 hour limit, a payee
// allowlist, an expiry date, a human approval threshold and a kill switch.
//
// A payment that breaks a rule is not reverted with a panic. It is refused
// and written to the tab's public log, so the owner can see exactly what the
// agent tried to do. Several refusals in a row trip the tripwire and freeze
// the tab on its own, which is what stops a prompt-injected agent that keeps
// retrying.
//
// Everything a tab does is readable: the page at /r/nym-opentab001/tab:tab/ID
// shows each rule in plain English next to a link to the line of code that
// enforces it.
package tab

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom = "ugnot"

	// MaxFeeBps is the hard ceiling on the service fee: 1%. The admin can
	// lower or raise the fee for new tabs, but never above this line, and
	// never for a tab that is already open (each tab locks its fee).
	MaxFeeBps int64 = 100

	maxLabelLen = 48
	maxMemoLen  = 140
	maxNameLen  = 32
	maxLogKept  = 250 // per tab; older entries are pruned
	maxFeedKept = 100 // global "bouncer's book" of refused payments
	maxPayees   = 50

	window = 24 * time.Hour
)

// Entry kinds, as written to a tab's log.
const (
	KindOpened    = "opened"
	KindFunded    = "funded"
	KindPaid      = "paid"
	KindBlocked   = "blocked"
	KindQueued    = "needs-approval"
	KindApproved  = "approved"
	KindRejected  = "rejected"
	KindFrozen    = "frozen"
	KindUnfrozen  = "unfrozen"
	KindTripwire  = "tripwire"
	KindRules     = "rules-changed"
	KindPayee     = "payee-changed"
	KindAgent     = "agent-changed"
	KindWithdrawn = "withdrawn"
	KindClosed    = "closed"
)

// Tab is one agent's spending account.
type Tab struct {
	ID    uint64
	Label string
	Owner address
	Agent address

	// Money. Balance is what the agent can still spend. Reserved is money
	// set aside for payments waiting on the owner's approval.
	Balance  int64
	Reserved int64
	FeeBps   int64 // locked when the tab is opened

	// Rules. A zero value switches a rule off, except where noted.
	MaxPerPayment int64     // hard cap on a single payment
	DailyLimit    int64     // cap on payments in a rolling 24h window
	AskAbove      int64     // payments above this wait for the owner
	ExpiresAt     time.Time // zero = never expires
	AnyPayee      bool      // false (default) = allowlisted payees only
	Tripwire      int       // refusals in a row that freeze the tab

	payees *avl.Tree // address string -> name string

	// The 24h window.
	WindowStart time.Time
	WindowSpent int64

	// Kill switch.
	Frozen       bool
	FrozenReason string
	Closed       bool
	Strikes      int // refusals in a row since the last good payment

	pending *avl.Tree // padded request id -> *Request
	nextReq uint64

	log    *avl.Tree // padded seq -> Entry
	logSeq uint64

	// Lifetime counters.
	TotalPaid    int64
	TotalFees    int64
	PaidCount    int
	BlockedCount int
	CreatedAt    time.Time
}

// Request is a payment that is waiting for the owner's approval.
type Request struct {
	ID     uint64
	To     address
	Amount int64
	Fee    int64
	Memo   string
	At     time.Time
}

// Entry is one line in a tab's public log.
type Entry struct {
	Seq    uint64
	Kind   string
	Amount int64
	To     address
	Memo   string
	Note   string
	At     int64 // unix seconds
	Height int64
}

// FeedItem is one refused payment in the global bouncer's book.
type FeedItem struct {
	TabID  uint64
	To     address
	Amount int64
	Reason string
	Memo   string
	At     int64 // unix seconds
}

var (
	tabs    = avl.NewTree() // padded id -> *Tab
	byOwner = avl.NewTree() // owner/padded id -> true
	byAgent = avl.NewTree() // agent/padded id -> true
	nextID  uint64

	feed    = avl.NewTree() // padded seq -> FeedItem
	feedSeq uint64

	admin    address
	treasury address
	feeBps   int64 = 50 // 0.5% for new tabs

	// Global counters for the home page.
	totalPaid    int64
	totalBlocked int
	totalFees    int64
	totalTrips   int

	pkgPath string // e.g. gno.land/r/nym-opentab001/tab
	webPath string // e.g. /r/nym-opentab001/tab
)

func init(cur realm) {
	admin = unsafe.OriginCaller()
	treasury = admin
	pkgPath = cur.PkgPath()
	webPath = strings.TrimPrefix(pkgPath, "gno.land")
}

// ---- small helpers ----

func now() time.Time { return time.Now() }

func height() int64 { return runtime.ChainHeight() }

func pad(n uint64) string {
	s := uitoa(n)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func uitoa(n uint64) string {
	if n == 0 {
		return "0"
	}
	var b [20]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	return string(b[i:])
}

func itoa(n int64) string {
	if n < 0 {
		return "-" + uitoa(uint64(-n))
	}
	return uitoa(uint64(n))
}

func clip(s string, max int) string {
	s = strings.TrimSpace(s)
	if len(s) > max {
		s = s[:max]
	}
	return s
}

func feeFor(amount, bps int64) int64 {
	if bps <= 0 || amount <= 0 {
		return 0
	}
	// Split the multiply so a huge amount cannot overflow int64.
	return amount/10000*bps + amount%10000*bps/10000
}

func getTab(id uint64) *Tab {
	v := tabs.Get(pad(id))
	if v == nil {
		panic("tab " + uitoa(id) + " does not exist")
	}
	return v.(*Tab)
}

func mustOwner(t *Tab, caller address) {
	if caller != t.Owner {
		panic("only the owner of tab " + uitoa(t.ID) + " can do this")
	}
}

func mustOpen(t *Tab) {
	if t.Closed {
		panic("tab " + uitoa(t.ID) + " is closed")
	}
}

func (t *Tab) addLog(kind string, amount int64, to address, memo, note string) {
	t.logSeq++
	t.log.Set(pad(t.logSeq), Entry{
		Seq:    t.logSeq,
		Kind:   kind,
		Amount: amount,
		To:     to,
		Memo:   memo,
		Note:   note,
		At:     now().Unix(),
		Height: height(),
	})
	for t.log.Size() > maxLogKept {
		k, _ := t.log.GetByIndex(0)
		t.log.Remove(k)
	}
}

func addFeed(t *Tab, to address, amount int64, reason, memo string) {
	feedSeq++
	feed.Set(pad(feedSeq), FeedItem{
		TabID:  t.ID,
		To:     to,
		Amount: amount,
		Reason: reason,
		Memo:   memo,
		At:     now().Unix(),
	})
	for feed.Size() > maxFeedKept {
		k, _ := feed.GetByIndex(0)
		feed.Remove(k)
	}
}

// rollWindow starts a fresh 24h window when the current one has ended.
func (t *Tab) rollWindow(at time.Time) {
	if t.WindowStart.IsZero() || !at.Before(t.WindowStart.Add(window)) {
		t.WindowStart = at
		t.WindowSpent = 0
	}
}

// leftInWindow is what the agent may still spend before the 24h limit.
// It returns -1 when there is no daily limit.
func (t *Tab) leftInWindow(at time.Time) int64 {
	if t.DailyLimit <= 0 {
		return -1
	}
	spent := t.WindowSpent
	if t.WindowStart.IsZero() || !at.Before(t.WindowStart.Add(window)) {
		spent = 0
	}
	left := t.DailyLimit - spent
	if left < 0 {
		return 0
	}
	return left
}

// send pays out of the realm. rlm must be the live crossing frame of
// this realm; it is checked because it is a secondary realm parameter.
func send(to address, amount int64, rlm realm) {
	if !rlm.IsCurrent() {
		panic("stale realm")
	}
	if amount <= 0 {
		return
	}
	bnk := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	bnk.SendCoins(rlm.Address(), to, chain.Coins{{denom, amount}})
}

// received returns the ugnot sent with this call. Coins only count when
// the caller is a wallet calling us directly (MsgCall); a script or another
// realm could have spent the envelope before reaching us.
func received(action string, rlm realm) int64 {
	if !rlm.IsCurrent() {
		panic("stale realm")
	}
	if !rlm.Previous().IsUserCall() {
		panic(action + ": send GNOT with a direct call from your wallet")
	}
	sent := unsafe.OriginSend()
	for _, c := range sent {
		if c.Denom != denom {
			panic("only ugnot is accepted")
		}
	}
	return sent.AmountOf(denom)
}
