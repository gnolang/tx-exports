package roundtab

import (
	"strconv"
	"strings"
	"time"
)

// RoundTab keeps a shared tab for a group: every expense is written down,
// members' nets are derived from the ledger, and the realm prints the
// shortest reasonable list of "who pays whom" to settle the tab.
//
// Money is stored as int64 in the smallest unit of the tab's currency
// (won for KRW, cents for USD, ugnot for GNOT). The realm never holds funds:
// it is a book of record, not a custodian.

// Member is one person on a tab.
type Member struct {
	Addr     address
	Name     string
	Net      int64 // >0: the tab owes them; <0: they owe the tab. Sum is always 0.
	Paid     int64 // gross expenses this member paid
	JoinedAt time.Time
}

// Expense is one bill paid by one member for a set of participants.
type Expense struct {
	ID           int
	Payer        address
	Amount       int64
	Participants []address
	Note         string
	CreatedAt    time.Time
}

// Settlement is a payment from one member to another. It only moves money in
// the ledger once the receiver confirms it, so a debtor cannot clear a debt by
// claiming to have paid.
type Settlement struct {
	ID         int
	From       address
	To         address
	Amount     int64
	Note       string
	Status     string // "pending", "confirmed" or "canceled"
	CreatedAt  time.Time
	ResolvedAt time.Time
}

// Status values for Settlement.
const (
	StatusPending   = "pending"
	StatusConfirmed = "confirmed"
	StatusCanceled  = "canceled"
)

// Entry kinds recorded in the receipt chain.
const (
	KindExpense    = "expense"
	KindSettlement = "settlement"
)

// Entry is one immutable line of a tab's receipt chain. Every entry hashes the
// entry before it, so the whole history can be re-checked on chain.
type Entry struct {
	Seq      int
	Kind     string
	RefID    int
	Actor    address // who recorded the entry
	From     address
	Amount   int64
	Detail   string // canonical participants (expense) or receiver (settlement)
	Note     string
	At       time.Time
	PrevHash string
	Hash     string
}

// Tab is a single shared tab.
type Tab struct {
	ID          int
	Name        string
	Currency    string
	Owner       address
	Members     []*Member
	Expenses    []*Expense
	Settlements []*Settlement
	Entries     []*Entry
	Closed      bool
	CreatedAt   time.Time
	ClosedAt    time.Time
}

// KeeperStats counts what one address has done across tabs.
type KeeperStats struct {
	Addr         address
	TabsCreated  int
	TabsJoined   int
	Confirmed    int   // settlements this address confirmed as receiver
	VolumeSettled int64 // total value this address paid out in confirmed settlements
}

// Transfer is one line of the settle-up plan.
type Transfer struct {
	From   address
	To     address
	Amount int64
}

// --- state ---

var (
	tabs             []*Tab
	nextTabID        = 1
	nextSettlementID = 1
	keepers          map[address]*KeeperStats
)

// --- small helpers ---

func memberOf(t *Tab, addr address) *Member {
	for _, m := range t.Members {
		if m.Addr == addr {
			return m
		}
	}
	return nil
}

func settlementOf(t *Tab, id int) *Settlement {
	for _, s := range t.Settlements {
		if s.ID == id {
			return s
		}
	}
	return nil
}

func tabByID(id int) *Tab {
	if id < 1 || id > len(tabs) {
		return nil
	}
	return tabs[id-1]
}

func findSettlement(id int) (*Tab, *Settlement) {
	for _, t := range tabs {
		if s := settlementOf(t, id); s != nil {
			return t, s
		}
	}
	return nil, nil
}

func keeperOf(addr address) *KeeperStats {
	if keepers == nil {
		keepers = make(map[address]*KeeperStats)
	}
	k, ok := keepers[addr]
	if !ok {
		k = &KeeperStats{Addr: addr}
		keepers[addr] = k
	}
	return k
}

// totalSpent is the sum of every expense written on the tab.
func totalSpent(t *Tab) int64 {
	var sum int64
	for _, e := range t.Expenses {
		sum += e.Amount
	}
	return sum
}

// settledAmount is the sum of confirmed settlements.
func settledAmount(t *Tab) int64 {
	var sum int64
	for _, s := range t.Settlements {
		if s.Status == StatusConfirmed {
			sum += s.Amount
		}
	}
	return sum
}

func isSettled(t *Tab) bool {
	for _, m := range t.Members {
		if m.Net != 0 {
			return false
		}
	}
	return true
}

func pendingCount(t *Tab) int {
	n := 0
	for _, s := range t.Settlements {
		if s.Status == StatusPending {
			n++
		}
	}
	return n
}

// maxAmount keeps every amount inside a sane range so a single line can never
// overflow the int64 arithmetic the zero-sum invariant depends on.
const maxAmount = int64(1000000000000) // 1,000,000,000,000

// splitEven divides amount over n participants; the first `amount%n`
// participants carry one extra unit so the shares always add up exactly.
func splitEven(amount int64, n int) []int64 {
	shares := make([]int64, n)
	if n == 0 {
		return shares
	}
	base := amount / int64(n)
	rem := amount % int64(n)
	for i := 0; i < n; i++ {
		shares[i] = base
		if int64(i) < rem {
			shares[i]++
		}
	}
	return shares
}

// parseAddr turns a user supplied string into an address. Gno addresses start
// with "g1" and are 40 bech32 characters long; anything else is rejected
// before the conversion so a typo cannot abort a whole transaction with a panic.
func parseAddr(s string) (address, error) {
	s = strings.TrimSpace(s)
	if len(s) < 38 || len(s) > 45 || !strings.HasPrefix(s, "g1") {
		return address(""), errInvalidAddress
	}
	for _, r := range s {
		if (r < 'a' || r > 'z') && (r < '0' || r > '9') {
			return address(""), errInvalidAddress
		}
	}
	return address(s), nil
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// formatAmount prints an int64 with thousands separators.
func formatAmount(v int64) string {
	neg := v < 0
	if neg {
		v = -v
	}
	s := strconv.FormatInt(v, 10)
	out := make([]byte, 0, len(s)+len(s)/3+1)
	for i := 0; i < len(s); i++ {
		if i > 0 && (len(s)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, s[i])
	}
	if neg {
		return "-" + string(out)
	}
	return string(out)
}

func abs64(v int64) int64 {
	if v < 0 {
		return -v
	}
	return v
}
