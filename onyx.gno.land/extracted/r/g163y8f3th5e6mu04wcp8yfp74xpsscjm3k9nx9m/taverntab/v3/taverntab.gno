// Tavern Tab — shared tabs for the crew, settled in GNOT.
//
// A tab is a shared bill. One member pays for a round, the realm splits it
// evenly across everyone at the table, and everyone can settle their part
// straight from their own wallet. No IOUs, no screenshots in the group chat,
// no "I'll get you next time": the balance is on-chain and the payment moves
// real coins through the banker.
//
// The math lives in gno.land/p/g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m/tabkit
// so this realm stays a small, readable state machine.
package taverntab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m/tabkit"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	// RealmPath is this realm's own package path, used to build links and
	// copy-paste gnokey commands inside Render.
	RealmPath = "gno.land/r/g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m/taverntab/v3"
	// LinkBase is RealmPath without the gno.land/r/ prefix: that is how gnoweb
	// addresses a realm ("/r/<base>"), and it is also how the actions links
	// ("/r/<base>$help&func=...") reach a function form.
	LinkBase = "g163y8f3th5e6mu04wcp8yfp74xpsscjm3k9nx9m/taverntab/v3"

	maxTitleLen = 60
	maxNameLen  = 24
	maxNoteLen  = 80
	maxMembers  = 12
	maxRounds   = 200
)

// Member is one person at the table.
type Member struct {
	Addr   address
	Name   string
	Joined time.Time
}

// Round is one expense a member paid for the whole crew, with the shares
// frozen at the moment it was added.
type Round struct {
	No     int
	Payer  address
	Amount int64
	Note   string
	At     time.Time
	Shares []tabkit.Share
}

// Payment is a settlement that already moved coins on-chain.
type Payment struct {
	From   address
	To     address
	Amount int64
	At     time.Time
}

// Tab is one shared bill.
type Tab struct {
	ID       uint64
	Title    string
	Host     address
	Opened   time.Time
	Closed   bool
	Members  []Member
	Rounds   []Round
	Payments []Payment
}

var (
	tabs   avl.Tree // "000001" -> *Tab, so iteration is oldest-first
	nextID uint64
)

// --- crossing API -----------------------------------------------------------

// OpenTab opens a tab with the caller as host and first member.
// Returns the new tab id.
func OpenTab(cur realm, title string) uint64 {
	caller := cur.Previous().Address()
	title = strings.TrimSpace(title)
	if title == "" {
		panic("give your tab a name")
	}
	if len(title) > maxTitleLen {
		panic(ufmt.Sprintf("tab name is %d characters, the limit is %d", len(title), maxTitleLen))
	}

	nextID++
	now := time.Now()
	t := &Tab{
		ID:      nextID,
		Title:   title,
		Host:    caller,
		Opened:  now,
		Members: []Member{{Addr: caller, Joined: now}},
	}
	tabs.Set(idKey(nextID), t)

	chain.Emit("TabOpened",
		"id", idKey(nextID),
		"host", caller.String(),
		"title", title,
	)
	return nextID
}

// JoinTab seats the caller at the table. Open tabs are open to anyone who
// finds them; the name is just what the crew sees.
func JoinTab(cur realm, id uint64, name string) {
	t := mustTab(id)
	if t.Closed {
		panic("this tab is closed")
	}
	caller := cur.Previous().Address()
	if _, ok := t.memberIndex(caller); ok {
		panic("you are already at this table")
	}
	if len(t.Members) >= maxMembers {
		panic(ufmt.Sprintf("a tab seats at most %d people", maxMembers))
	}
	name = strings.TrimSpace(name)
	if len(name) > maxNameLen {
		panic(ufmt.Sprintf("name is %d characters, the limit is %d", len(name), maxNameLen))
	}

	t.Members = append(t.Members, Member{Addr: caller, Name: name, Joined: time.Now()})

	chain.Emit("MemberJoined",
		"id", idKey(id),
		"member", caller.String(),
		"name", name,
	)
}

// SetName changes the caller's display name at a tab.
func SetName(cur realm, id uint64, name string) {
	t := mustTab(id)
	caller := cur.Previous().Address()
	i, ok := t.memberIndex(caller)
	if !ok {
		panic("you are not at this table")
	}
	name = strings.TrimSpace(name)
	if len(name) > maxNameLen {
		panic(ufmt.Sprintf("name is %d characters, the limit is %d", len(name), maxNameLen))
	}
	t.Members[i].Name = name
}

// AddRound records that the caller paid amount ugnot for everyone at the table.
// The amount is split as evenly as whole ugnot allows, with the odd ugnot going
// to the members listed first (the host included), so the shares always add up.
func AddRound(cur realm, id uint64, amount int64, note string) {
	t := mustTab(id)
	if t.Closed {
		panic("this tab is closed")
	}
	caller := cur.Previous().Address()
	if _, ok := t.memberIndex(caller); !ok {
		panic("join the tab before adding a round")
	}
	if amount <= 0 {
		panic("a round has to cost something")
	}
	if len(t.Rounds) >= maxRounds {
		panic(ufmt.Sprintf("a tab holds at most %d rounds", maxRounds))
	}
	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic(ufmt.Sprintf("note is %d characters, the limit is %d", len(note), maxNoteLen))
	}

	parts := tabkit.Split(amount, len(t.Members))
	shares := make([]tabkit.Share, len(t.Members))
	for i, m := range t.Members {
		shares[i] = tabkit.Share{Addr: m.Addr, Amount: parts[i]}
	}

	t.Rounds = append(t.Rounds, Round{
		No:     len(t.Rounds) + 1,
		Payer:  caller,
		Amount: amount,
		Note:   note,
		At:     time.Now(),
		Shares: shares,
	})

	chain.Emit("RoundAdded",
		"id", idKey(id),
		"round", strconv.Itoa(len(t.Rounds)),
		"payer", caller.String(),
		"amount", strconv.FormatInt(amount, 10),
		"note", note,
	)
}

// Settle pays the caller's open debt to another member. The caller attaches the
// GNOT to the transaction with -send; the realm forwards it to the member they
// owe. Paying part of the debt is fine, paying more than the debt is not.
//
// Only a direct user transaction (maketx call) is accepted: it is the only
// shape in which OriginSend describes coins that really landed here.
func Settle(cur realm, id uint64, to address) {
	if !cur.Previous().IsUserCall() {
		panic("settle with a direct user call (gnokey maketx call)")
	}
	t := mustTab(id)
	if t.Closed {
		panic("this tab is closed")
	}
	caller := cur.Previous().Address()
	if _, ok := t.memberIndex(caller); !ok {
		panic("you are not at this table")
	}
	if _, ok := t.memberIndex(to); !ok {
		panic("that address is not at this table")
	}
	if caller == to {
		panic("you cannot settle with yourself")
	}

	owed := t.owedTo(caller, to)
	if owed <= 0 {
		panic("you do not owe that member anything")
	}
	sent := unsafe.OriginSend().AmountOf("ugnot")
	if sent <= 0 {
		panic("attach the payment to the call with -send")
	}
	if sent > owed {
		panic(ufmt.Sprintf("you owe %s ugnot, but sent %s", strconv.FormatInt(owed, 10), strconv.FormatInt(sent, 10)))
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{"ugnot", sent}})

	t.Payments = append(t.Payments, Payment{
		From:   caller,
		To:     to,
		Amount: sent,
		At:     time.Now(),
	})

	chain.Emit("Settled",
		"id", idKey(id),
		"from", caller.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(sent, 10),
	)
}

// CloseTab closes the tab once every balance is zero. Only the host can.
func CloseTab(cur realm, id uint64) {
	t := mustTab(id)
	if t.Closed {
		panic("this tab is already closed")
	}
	if cur.Previous().Address() != t.Host {
		panic("only the host can close this tab")
	}
	for _, n := range t.positions() {
		if n.Amount != 0 {
			panic("the tab still has open balances — settle up first")
		}
	}
	t.Closed = true

	chain.Emit("TabClosed", "id", idKey(id))
}

// --- read helpers -----------------------------------------------------------

// TabCount returns how many tabs have ever been opened.
func TabCount() int { return tabs.Size() }

// GetTitle returns a tab's title, or "" when it does not exist.
func GetTitle(id uint64) string {
	if !tabs.Has(idKey(id)) {
		return ""
	}
	return tabs.Get(idKey(id)).(*Tab).Title
}

// --- internal helpers -------------------------------------------------------

func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

func mustTab(id uint64) *Tab {
	if !tabs.Has(idKey(id)) {
		panic(ufmt.Sprintf("tab #%d does not exist", id))
	}
	return tabs.Get(idKey(id)).(*Tab)
}

func (t *Tab) memberIndex(addr address) (int, bool) {
	for i, m := range t.Members {
		if m.Addr == addr {
			return i, true
		}
	}
	return -1, false
}

func (t *Tab) memberName(addr address) string {
	for _, m := range t.Members {
		if m.Addr == addr {
			if m.Name != "" {
				return m.Name
			}
			return tabkit.ShortAddr(addr)
		}
	}
	return tabkit.ShortAddr(addr)
}

func (t *Tab) addrs() []address {
	out := make([]address, len(t.Members))
	for i, m := range t.Members {
		out[i] = m.Addr
	}
	return out
}

func (t *Tab) ledgerRounds() []tabkit.Round {
	out := make([]tabkit.Round, len(t.Rounds))
	for i, r := range t.Rounds {
		out[i] = tabkit.Round{Payer: r.Payer, Amount: r.Amount, Shares: r.Shares}
	}
	return out
}

func (t *Tab) ledgerPayments() []tabkit.Payment {
	out := make([]tabkit.Payment, len(t.Payments))
	for i, p := range t.Payments {
		out[i] = tabkit.Payment{From: p.From, To: p.To, Amount: p.Amount}
	}
	return out
}

// positions nets every round against every settlement payment made so far.
func (t *Tab) positions() []tabkit.Net {
	nets := tabkit.NetBalances(t.addrs(), t.ledgerRounds())
	tabkit.ApplyPayments(nets, t.ledgerPayments())
	return nets
}

// transfers is what the realm tells everyone to do next.
func (t *Tab) transfers() []tabkit.Transfer {
	return tabkit.Settle(t.positions())
}

// owedTo is what from still owes to, according to the current suggestions.
func (t *Tab) owedTo(from, to address) int64 {
	for _, tr := range t.transfers() {
		if tr.From == from && tr.To == to {
			return tr.Amount
		}
	}
	return 0
}

func (t *Tab) total() int64 {
	var sum int64
	for _, r := range t.Rounds {
		sum += r.Amount
	}
	return sum
}

func (t *Tab) paidBy(addr address) int64 {
	var sum int64
	for _, r := range t.Rounds {
		if r.Payer == addr {
			sum += r.Amount
		}
	}
	return sum
}

func (t *Tab) shareOf(addr address) int64 {
	var sum int64
	for _, r := range t.Rounds {
		for _, s := range r.Shares {
			if s.Addr == addr {
				sum += s.Amount
			}
		}
	}
	return sum
}

// settled is the net GNOT that moved for addr: negative when they paid,
// positive when they were paid, so it reads in the same direction as Position.
func (t *Tab) settled(addr address) int64 {
	var sum int64
	for _, p := range t.Payments {
		if p.From == addr {
			sum -= p.Amount
		}
		if p.To == addr {
			sum += p.Amount
		}
	}
	return sum
}
