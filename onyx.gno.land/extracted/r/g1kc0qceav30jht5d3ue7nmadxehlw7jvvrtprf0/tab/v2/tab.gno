// Package tab is a shared bar tab that lives on chain.
//
// A group opens a tab, everyone logs what they paid for, and the realm keeps a
// running net balance per person. When it's time to square up, it works out
// the fewest payments that clear everyone (see gno.land/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle).
// GNOT tabs can be paid off right here: the coins pass straight through the
// realm to whoever is owed. Tabs in other currencies (USD, EUR, NGN...) are
// settled off chain, and the person who received the money confirms it.
package tab

import (
	"strconv"
	"strings"
	"time"

	"chain/runtime"

	"gno.land/p/g1kc0qceav30jht5d3ue7nmadxehlw7jvvrtprf0/settle"
	"gno.land/p/nt/avl/v0"
)

const (
	maxMembers  = 24
	maxSplit    = 24
	maxNameLen  = 48
	maxMemoLen  = 80
	minNickLen  = 2
	maxNickLen  = 16
	ledgerPage  = 20
	denom       = "ugnot"
	gnotDecimal = 6
)

type Kind int

const (
	Expense Kind = iota
	Payment
)

// Share is one person's part of an expense.
type Share struct {
	Who    address
	Amount int64
}

// Entry is one line in a tab's ledger. Entries are never deleted, only voided,
// so the history always adds up.
type Entry struct {
	N       int
	Kind    Kind
	Memo    string
	Amount  int64
	From    address // who paid the bill, or who sent the payment
	To      address // payments only
	Shares  []Share // expenses only
	OnChain bool    // payment moved real GNOT through this realm
	At      time.Time
	Height  int64
	Voided  bool
}

type Tab struct {
	ID        int
	Name      string
	Currency  string
	Decimals  int
	CreatedBy address
	CreatedAt time.Time

	members []address
	nicks   avl.Tree // address -> nickname
	byNick  avl.Tree // nickname -> address string
	net     avl.Tree // address -> int64 (positive: is owed)
	paid    avl.Tree // address -> int64, total bills this person picked up
	ledger  avl.Tree // padded entry number -> *Entry
	spent   int64    // sum of live expenses
	settled int64    // sum of live payments
}

var (
	tabs     avl.Tree // padded id -> *Tab
	byMember avl.Tree // address -> *avl.Tree (padded id -> true)
	lastID   int

	// Running totals shown on the home page.
	gnotRouted int64
	payments   int

	// Every ledger line across all tabs, in order, for the activity feeds.
	activity avl.Tree // padded sequence -> activityRef
	lastSeq  int
)

// activityRef points at one ledger entry on one tab.
type activityRef struct {
	Tab   int
	Entry int
}

func pad(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 10-len(s)) + s
}

func getTab(id int) *Tab {
	v := tabs.Get(pad(id))
	if v == nil {
		panic("no tab #" + strconv.Itoa(id))
	}
	return v.(*Tab)
}

// --- members & names -------------------------------------------------------

func (t *Tab) isMember(a address) bool {
	return t.net.Has(a.String())
}

func (t *Tab) mustBeMember(a address) {
	if !t.isMember(a) {
		panic("you're not on this tab")
	}
}

func (t *Tab) addMember(a address) {
	if !a.IsValid() {
		panic("invalid address: " + string(a))
	}
	if t.isMember(a) {
		return
	}
	if len(t.members) >= maxMembers {
		panic("a tab holds at most " + strconv.Itoa(maxMembers) + " people")
	}
	t.members = append(t.members, a)
	t.net.Set(a.String(), int64(0))

	ids, _ := byMember.Get(a.String()).(*avl.Tree)
	if ids == nil {
		ids = avl.NewTree()
		byMember.Set(a.String(), ids)
	}
	ids.Set(pad(t.ID), true)
}

func (t *Tab) setNick(a address, nick string) {
	nick = strings.ToLower(strings.TrimSpace(nick))
	if old, ok := t.nicks.Get(a.String()).(string); ok {
		t.byNick.Remove(old)
		t.nicks.Remove(a.String())
	}
	if nick == "" {
		return
	}
	if !validNick(nick) {
		panic("nicknames are 2-16 characters: a-z, 0-9, - and _")
	}
	if t.byNick.Has(nick) {
		panic("someone on this tab is already called " + nick)
	}
	t.nicks.Set(a.String(), nick)
	t.byNick.Set(nick, a.String())
}

func validNick(s string) bool {
	if len(s) < minNickLen || len(s) > maxNickLen {
		return false
	}
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_'
		if !ok {
			return false
		}
	}
	// Never let a nickname pass for an address.
	return !strings.HasPrefix(s, "g1")
}

// resolve turns "alice" or "g1..." into a member address.
func (t *Tab) resolve(who string) address {
	who = strings.TrimSpace(who)
	if s, ok := t.byNick.Get(strings.ToLower(who)).(string); ok {
		return address(s)
	}
	a := address(who)
	if !t.isMember(a) {
		panic("not on this tab: " + who)
	}
	return a
}

func (t *Tab) netOf(a address) int64 {
	v, _ := t.net.Get(a.String()).(int64)
	return v
}

func (t *Tab) bump(tree *avl.Tree, a address, by int64) {
	v, _ := tree.Get(a.String()).(int64)
	tree.Set(a.String(), v+by)
}

// --- ledger ------------------------------------------------------------------

func (t *Tab) append(e *Entry) int {
	e.N = t.ledger.Size() + 1
	e.At = time.Now()
	e.Height = runtime.ChainHeight()
	t.ledger.Set(pad(e.N), e)
	lastSeq++
	activity.Set(pad(lastSeq), activityRef{t.ID, e.N})
	return e.N
}

func (t *Tab) entry(n int) *Entry {
	e, _ := t.ledger.Get(pad(n)).(*Entry)
	if e == nil {
		panic("no entry #" + strconv.Itoa(n) + " on this tab")
	}
	return e
}

// apply books an entry's effect on balances; sign is +1 to book, -1 to void.
func (t *Tab) apply(e *Entry, sign int64) {
	switch e.Kind {
	case Expense:
		t.bump(&t.net, e.From, sign*e.Amount)
		t.bump(&t.paid, e.From, sign*e.Amount)
		for _, s := range e.Shares {
			t.bump(&t.net, s.Who, -sign*s.Amount)
		}
		t.spent += sign * e.Amount
	case Payment:
		// Paying down a debt moves the payer up and the payee down.
		t.bump(&t.net, e.From, sign*e.Amount)
		t.bump(&t.net, e.To, -sign*e.Amount)
		t.settled += sign * e.Amount
	}
}

// parseSplit reads "" / "all" (everyone, evenly) or a list like
// "alice, bob:2, g1xyz..." where :N is a weight.
func (t *Tab) parseSplit(among string, amount int64) []Share {
	among = strings.TrimSpace(among)
	var who []address
	var weights []int64
	if among == "" || strings.EqualFold(among, "all") || among == "*" {
		for _, m := range t.members {
			who = append(who, m)
			weights = append(weights, 1)
		}
	} else {
		seen := map[address]bool{}
		for _, part := range strings.FieldsFunc(among, func(r rune) bool { return r == ',' || r == ' ' || r == ';' }) {
			name, w := part, int64(1)
			if i := strings.LastIndexByte(part, ':'); i > 0 {
				n, err := strconv.ParseInt(part[i+1:], 10, 64)
				if err != nil || n < 1 || n > settle.MaxWeight {
					panic("bad weight in " + part + " (use name:2, max 1000)")
				}
				name, w = part[:i], n
			}
			a := t.resolve(name)
			if seen[a] {
				panic(name + " is listed twice")
			}
			seen[a] = true
			who = append(who, a)
			weights = append(weights, w)
		}
	}
	if len(who) == 0 {
		panic("split it between at least one person")
	}
	if len(who) > maxSplit {
		panic("too many people in one split")
	}
	parts, err := settle.Split(amount, weights)
	if err != nil {
		panic(err.Error())
	}
	shares := make([]Share, len(who))
	for i := range who {
		shares[i] = Share{who[i], parts[i]}
	}
	return shares
}

// checkPayment makes sure a payment only ever pays down a real debt: the
// sender must owe, the receiver must be owed, and it can't overshoot either.
func (t *Tab) checkPayment(from, to address, amount int64) {
	if from == to {
		panic("can't pay yourself")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	owes := -t.netOf(from)
	owed := t.netOf(to)
	if owes <= 0 {
		panic("the payer doesn't owe anything on this tab")
	}
	if owed <= 0 {
		panic("the recipient isn't owed anything on this tab")
	}
	if amount > owes || amount > owed {
		limit := owes
		if owed < limit {
			limit = owed
		}
		panic("that's more than is owed; at most " + t.fmt(limit) + " " + t.Currency)
	}
}

func (t *Tab) balances() map[string]int64 {
	m := map[string]int64{}
	for _, a := range t.members {
		if v := t.netOf(a); v != 0 {
			m[a.String()] = v
		}
	}
	return m
}

func (t *Tab) plan() []settle.Transfer {
	p, err := settle.Plan(t.balances())
	if err != nil {
		// Balances are only ever moved in matching pairs, so this would be a bug.
		panic("tab is out of balance: " + err.Error())
	}
	return p
}

func (t *Tab) fmt(n int64) string {
	if t.isGNOT() {
		return fmtGNOT(n)
	}
	return settle.FormatAmount(n, t.Decimals)
}

func (t *Tab) isGNOT() bool { return t.Currency == "GNOT" }

// currencyInfo accepts GNOT or a three-letter code. A few currencies have no
// minor unit in everyday use; everything else gets two decimals.
func currencyInfo(c string) (string, int) {
	c = strings.ToUpper(strings.TrimSpace(c))
	if c == "" || c == "GNOT" {
		return "GNOT", gnotDecimal
	}
	if len(c) != 3 {
		panic("currency must be GNOT or a 3-letter code like USD")
	}
	for _, r := range c {
		if r < 'A' || r > 'Z' {
			panic("currency must be GNOT or a 3-letter code like USD")
		}
	}
	switch c {
	case "JPY", "KRW", "VND", "CLP", "ISK", "UGX", "XOF", "XAF":
		return c, 0
	}
	return c, 2
}

func cleanText(s string, max int, what string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		panic(what + " can't be empty")
	}
	if len(s) > max {
		panic(what + " is too long (max " + strconv.Itoa(max) + " bytes)")
	}
	return s
}
