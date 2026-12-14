// Package taverntab is Tavern Tab: group bills, split exactly and
// settled in as few payments as possible, entirely in one Gno realm.
//
// The problem is older than blockchains. Four friends share a house,
// a trip, a hackathon weekend. Everyone pays for something; nobody
// pays for everything. At the end there is a spreadsheet, a group
// chat, eleven "you owe me" messages, and one ugnot of rounding
// error that two people will argue about on principle.
//
// Tavern Tab keeps the ledger where everyone can read it and nobody
// can quietly edit it:
//
//   - Open a tab with your friends' addresses. Member addresses are
//     bech32-checksum-verified on-chain, so a typo is a rejected
//     transaction instead of money sent to an address nobody owns.
//   - Record expenses as they happen: who paid, how much, and how it
//     splits — equally, across a subset, or with weights (the friend
//     who brought two kids pays three shares of the villa).
//     Splitting uses largest-remainder apportionment, so shares
//     always sum to the expense to the exact ugnot.
//   - Whenever anyone asks "so who owes whom?", the realm nets the
//     whole history and answers with a settlement plan of at most
//     n-1 payments for n members, exact matches first.
//   - Pay your line of the plan through the realm. The coins are
//     forwarded to your creditor in the same transaction and the
//     payment is written into the ledger, so the plan is always
//     current and double-paying is rejected, not discovered later.
//
// The realm never custodies funds. There is no escrow to drain, no
// admin key, no fee, no upgrade path and no token. The only thing
// stored here is the truth about who paid for dinner — and that,
// experience suggests, is the part worth putting on a blockchain.
//
// Built for the Gnome Tavern hackathon (December 2026). Independent
// project; not affiliated with or endorsed by gno.land or DoraHacks.
package taverntab

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Limits. These are not arbitrary: MaxAmountUgnot × MaxWeight stays
// below 10^18 so apportionment can never overflow int64, and the
// member/expense caps keep every Render and every plan computation
// comfortably inside query gas.
const (
	MaxMembers       = 32
	MaxExpenses      = 400 // per tab
	MaxWeight        = 1000
	MaxAmountUgnot   = 1000000000000000 // 10^15 ugnot = 10^9 GNOT
	maxNameBytes     = 64
	maxTitleBytes    = 96
	maxNoteBytes     = 280
	maxMemberNameLen = 32
)

type member struct {
	addr address
	name string // self-chosen label, may be empty
}

type share struct {
	member int // index into tab.members
	weight int64
	amount int64 // apportioned ugnot, fixed at record time
}

type expense struct {
	id         int
	title      string
	note       string
	amount     int64
	payer      int // member index who fronted the money
	recordedBy int // member index who wrote it down
	shares     []share
	at         int64 // unix seconds, block time
	voided     bool
	voidReason string
}

type settlement struct {
	id     int
	from   int
	to     int
	amount int64
	at     int64
}

type tab struct {
	id          int
	name        string
	description string
	creator     address
	members     []member
	expenses    []expense
	settlements []settlement
	closed      bool
	createdAt   int64
}

// All state: one slice. Tabs are append-only and ids are 1-based
// positions, so a tab link never changes meaning. Nothing here is
// ever deleted — voided expenses stay visible with their reason,
// because a ledger you can silently rewrite is a spreadsheet.
var tabs []*tab

// ------------------------------------------------------------------
// Opening and tending a tab
// ------------------------------------------------------------------

// CreateTab opens a tab and returns its id. membersCSV is a
// comma-separated list of g1… addresses; the caller is always a
// member (added first if not listed), duplicates are rejected, and
// every address must pass its bech32 checksum.
func CreateTab(cur realm, name, description, membersCSV string) int {
	caller := cur.Previous().Address()
	t := &tab{
		id:          len(tabs) + 1,
		name:        cleanText("tab name", name, maxNameBytes, true),
		description: cleanText("description", description, maxNoteBytes, false),
		creator:     caller,
		createdAt:   time.Now().Unix(),
	}
	t.members = append(t.members, member{addr: caller})
	for _, s := range splitCSV(membersCSV) {
		if !validAddress(s) {
			panic("not a valid gno.land address (checksum failed?): " + s)
		}
		if t.memberIndex(address(s)) >= 0 {
			panic("duplicate member: " + s)
		}
		t.members = append(t.members, member{addr: address(s)})
	}
	if len(t.members) < 2 {
		panic("a tab needs at least two members — splitting a bill with yourself is just paying it")
	}
	if len(t.members) > MaxMembers {
		panic("a tab holds at most " + strconv.Itoa(MaxMembers) + " members")
	}
	tabs = append(tabs, t)
	chain.Emit("TabCreated", "tab", strconv.Itoa(t.id), "creator", string(caller),
		"members", strconv.Itoa(len(t.members)))
	return t.id
}

// AddMember adds one more address to an open tab. Creator only:
// the person who opened the tab decides who is at the table. A new
// member starts at zero and only shares expenses recorded after
// they arrive (or earlier ones re-recorded to include them).
func AddMember(cur realm, tabID int, addr string) int {
	t := mustTab(tabID)
	t.mustBeOpen()
	if cur.Previous().Address() != t.creator {
		panic("only the tab creator can add members")
	}
	addr = strings.TrimSpace(addr)
	if !validAddress(addr) {
		panic("not a valid gno.land address (checksum failed?): " + addr)
	}
	if t.memberIndex(address(addr)) >= 0 {
		panic("already a member: " + addr)
	}
	if len(t.members) >= MaxMembers {
		panic("a tab holds at most " + strconv.Itoa(MaxMembers) + " members")
	}
	t.members = append(t.members, member{addr: address(addr)})
	chain.Emit("MemberAdded", "tab", strconv.Itoa(t.id), "member", addr)
	return len(t.members) // the new member's #number
}

// SetMyName labels the caller inside one tab ("Ari", "Bimo — driver").
// Names are per-tab and self-chosen; nobody can rename anybody else.
func SetMyName(cur realm, tabID int, name string) {
	t := mustTab(tabID)
	i := t.mustMember(cur.Previous().Address())
	t.members[i].name = cleanText("name", name, maxMemberNameLen, false)
}

// ------------------------------------------------------------------
// Expenses
// ------------------------------------------------------------------

// AddExpense records one expense and returns its id.
//
//   - amountUgnot: the full amount fronted, in ugnot (1 GNOT = 1,000,000).
//   - payer: who fronted it — "" for the caller, a member number like
//     "#2", or a full address. Recording for a friend who is driving
//     is normal; the ledger remembers who wrote it down, and the
//     payer, recorder or creator can void it if it is wrong.
//   - split: "" splits equally across everyone. Otherwise a
//     comma-separated list of members with optional weights:
//     "#1,#2:2,#4" means members 1, 2 and 4 share it, member 2
//     carrying a double share. Addresses work anywhere #numbers do.
//   - note: free text — a receipt link or hash fits well.
//
// Shares are apportioned once, here, and stored. Later members,
// renames and settlements never move a recorded share by one ugnot.
func AddExpense(cur realm, tabID int, title string, amountUgnot int64, payer, split, note string) int {
	t := mustTab(tabID)
	t.mustBeOpen()
	recorder := t.mustMember(cur.Previous().Address())
	if amountUgnot <= 0 {
		panic("amount must be positive")
	}
	if amountUgnot > MaxAmountUgnot {
		panic("amount exceeds the per-expense cap of " + formatGNOT(MaxAmountUgnot) + " GNOT")
	}
	if len(t.expenses) >= MaxExpenses {
		panic("this tab is full (" + strconv.Itoa(MaxExpenses) + " expenses) — settle it and open a fresh one")
	}
	payerIdx := recorder
	if strings.TrimSpace(payer) != "" {
		payerIdx = t.resolveMember(payer)
	}
	shares := t.parseSplit(split, amountUgnot)
	e := expense{
		id:         len(t.expenses) + 1,
		title:      cleanText("title", title, maxTitleBytes, true),
		note:       cleanText("note", note, maxNoteBytes, false),
		amount:     amountUgnot,
		payer:      payerIdx,
		recordedBy: recorder,
		shares:     shares,
		at:         time.Now().Unix(),
	}
	t.expenses = append(t.expenses, e)
	chain.Emit("ExpenseAdded", "tab", strconv.Itoa(t.id), "expense", strconv.Itoa(e.id),
		"amount_ugnot", strconv.FormatInt(amountUgnot, 10))
	return e.id
}

// VoidExpense strikes an expense from the balances while keeping it
// visible, with its reason, forever. The recorder, the payer or the
// tab creator may void. Balances and the plan simply recompute —
// if money already moved against a voided expense, the plan will
// calmly point the other way.
func VoidExpense(cur realm, tabID, expenseID int, reason string) {
	t := mustTab(tabID)
	t.mustBeOpen()
	caller := cur.Previous().Address()
	i := t.mustMember(caller)
	if expenseID < 1 || expenseID > len(t.expenses) {
		panic("no expense #" + strconv.Itoa(expenseID) + " on this tab")
	}
	e := &t.expenses[expenseID-1]
	if e.voided {
		panic("expense #" + strconv.Itoa(expenseID) + " is already void")
	}
	if i != e.recordedBy && i != e.payer && caller != t.creator {
		panic("only the recorder, the payer or the tab creator can void an expense")
	}
	e.voided = true
	e.voidReason = cleanText("reason", reason, maxNoteBytes, true)
	chain.Emit("ExpenseVoided", "tab", strconv.Itoa(t.id), "expense", strconv.Itoa(expenseID))
}

// ------------------------------------------------------------------
// Settling up — real coins, zero custody
// ------------------------------------------------------------------

// Pay settles (part of) what the caller owes, with actual ugnot
// attached to the call (-send). The realm forwards every ugnot to
// the creditor in the same transaction and writes the payment into
// the ledger; it never holds a balance of its own.
//
// The amount is capped at min(what you owe in total, what they are
// owed in total), so the classic group-chat accidents — paying
// twice, paying the wrong person, paying last week's number — are
// rejected transactions instead of awkward conversations. Partial
// payments are fine. Returns what the caller still owes overall.
func Pay(cur realm, tabID int, to string) int64 {
	// Coins attached to a message only provably landed at this realm
	// for a direct user call; an intermediate realm could have
	// consumed the envelope. Same guard as the official disperse demo.
	if !cur.Previous().IsUserCall() {
		panic("Pay must be called directly (gnokey maketx call), not through another realm")
	}
	t := mustTab(tabID)
	t.mustBeOpen()
	from := t.mustMember(cur.Previous().Address())
	dest := t.resolveMember(to)
	if dest == from {
		panic("you cannot settle with yourself")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach exactly one positive ugnot amount with -send, e.g. -send 2500000ugnot")
	}
	amount := sent[0].Amount
	nets := t.nets()
	if nets[from] >= 0 {
		panic("you do not owe anything on this tab right now")
	}
	if nets[dest] <= 0 {
		panic("that member is not owed anything on this tab right now — check the settlement plan")
	}
	if limit := min64(-nets[from], nets[dest]); amount > limit {
		panic("that overpays: at most " + strconv.FormatInt(limit, 10) + "ugnot (" +
			formatGNOT(limit) + " GNOT) can move between you two right now")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), t.members[dest].addr, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	t.settlements = append(t.settlements, settlement{
		id: len(t.settlements) + 1, from: from, to: dest,
		amount: amount, at: time.Now().Unix(),
	})
	chain.Emit("SettlementPaid", "tab", strconv.Itoa(t.id),
		"from", string(t.members[from].addr), "to", string(t.members[dest].addr),
		"amount_ugnot", strconv.FormatInt(amount, 10))
	return -(nets[from] + amount) // still owed by caller, >= 0
}

// CloseTab seals a tab whose balances are all zero. Creator only.
// A closed tab is a finished story: readable forever, editable never
// (unless the creator reopens it, which the ledger also shows).
func CloseTab(cur realm, tabID int) {
	t := mustTab(tabID)
	if cur.Previous().Address() != t.creator {
		panic("only the tab creator can close the tab")
	}
	if t.closed {
		panic("tab is already closed")
	}
	for _, n := range t.nets() {
		if n != 0 {
			panic("balances are not settled yet — see the settlement plan on the tab page")
		}
	}
	t.closed = true
	chain.Emit("TabClosed", "tab", strconv.Itoa(t.id))
}

// ReopenTab unseals a closed tab. Creator only.
func ReopenTab(cur realm, tabID int) {
	t := mustTab(tabID)
	if cur.Previous().Address() != t.creator {
		panic("only the tab creator can reopen the tab")
	}
	if !t.closed {
		panic("tab is not closed")
	}
	t.closed = false
	chain.Emit("TabReopened", "tab", strconv.Itoa(t.id))
}

// ------------------------------------------------------------------
// Queries (read-only; no key, no gas — gnokey query vm/qeval)
// ------------------------------------------------------------------

// TabCount returns how many tabs have ever been opened.
func TabCount() int { return len(tabs) }

// BalanceOf returns one member's net in ugnot: positive means the
// tab owes them, negative means they owe the tab. `who` is "#2" or
// a full address.
func BalanceOf(tabID int, who string) int64 {
	t := mustTab(tabID)
	return t.nets()[t.resolveMember(who)]
}

// IsSettled reports whether every balance on the tab is zero.
func IsSettled(tabID int) bool {
	for _, n := range mustTab(tabID).nets() {
		if n != 0 {
			return false
		}
	}
	return true
}

// Balances returns one CSV line per member:
// number,address,name,net_ugnot,paid_ugnot,share_ugnot,settled_ugnot
func Balances(tabID int) string {
	t := mustTab(tabID)
	nets, paid, owed, settled := t.ledger()
	var b strings.Builder
	b.WriteString("member,address,name,net_ugnot,fronted_ugnot,share_ugnot,settlements_net_ugnot\n")
	for i, m := range t.members {
		b.WriteString(strconv.Itoa(i+1) + "," + string(m.addr) + "," + csvField(m.name) + "," +
			strconv.FormatInt(nets[i], 10) + "," + strconv.FormatInt(paid[i], 10) + "," +
			strconv.FormatInt(owed[i], 10) + "," + strconv.FormatInt(settled[i], 10) + "\n")
	}
	return b.String()
}

// SettlementPlan returns the current plan as CSV:
// from_number,from_address,to_number,to_address,amount_ugnot
// An empty plan (header only) means the tab is settled.
func SettlementPlan(tabID int) string {
	t := mustTab(tabID)
	var b strings.Builder
	b.WriteString("from_member,from_address,to_member,to_address,amount_ugnot\n")
	for _, tr := range planTransfers(t.nets()) {
		b.WriteString(strconv.Itoa(tr.from+1) + "," + string(t.members[tr.from].addr) + "," +
			strconv.Itoa(tr.to+1) + "," + string(t.members[tr.to].addr) + "," +
			strconv.FormatInt(tr.amount, 10) + "\n")
	}
	return b.String()
}

// ExportCSV returns the tab's full expense ledger, voided rows
// included, for spreadsheets and auditors.
func ExportCSV(tabID int) string {
	t := mustTab(tabID)
	var b strings.Builder
	b.WriteString("expense,unix,title,amount_ugnot,payer_member,recorded_by,shares,voided,note\n")
	for _, e := range t.expenses {
		var parts []string
		for _, s := range e.shares {
			parts = append(parts, "#"+strconv.Itoa(s.member+1)+"="+strconv.FormatInt(s.amount, 10))
		}
		b.WriteString(strconv.Itoa(e.id) + "," + strconv.FormatInt(e.at, 10) + "," +
			csvField(e.title) + "," + strconv.FormatInt(e.amount, 10) + "," +
			strconv.Itoa(e.payer+1) + "," + strconv.Itoa(e.recordedBy+1) + "," +
			csvField(strings.Join(parts, " ")) + "," + strconv.FormatBool(e.voided) + "," +
			csvField(e.note) + "\n")
	}
	return b.String()
}

// Stats summarises the whole realm in one line of CSV.
func Stats() string {
	s := realmStats()
	return "tabs,expenses,settlements,volume_ugnot,settled_ugnot\n" +
		strconv.Itoa(s.tabs) + "," + strconv.Itoa(s.expenses) + "," +
		strconv.Itoa(s.settlements) + "," + strconv.FormatInt(s.volume, 10) + "," +
		strconv.FormatInt(s.settled, 10) + "\n"
}

// ------------------------------------------------------------------
// Internals
// ------------------------------------------------------------------

func mustTab(id int) *tab {
	if id < 1 || id > len(tabs) {
		panic("no tab #" + strconv.Itoa(id))
	}
	return tabs[id-1]
}

func (t *tab) mustBeOpen() {
	if t.closed {
		panic("tab #" + strconv.Itoa(t.id) + " is closed")
	}
}

func (t *tab) memberIndex(a address) int {
	for i, m := range t.members {
		if m.addr == a {
			return i
		}
	}
	return -1
}

func (t *tab) mustMember(a address) int {
	i := t.memberIndex(a)
	if i < 0 {
		panic("you are not a member of tab #" + strconv.Itoa(t.id))
	}
	return i
}

// resolveMember accepts "#2", "2" or a full member address. Member
// numbers are the difference between a CLI people use and one they
// abandon: nobody retypes 40 characters of bech32 at a dinner table.
func (t *tab) resolveMember(s string) int {
	s = strings.TrimSpace(s)
	if strings.HasPrefix(s, "#") {
		s = s[1:]
	}
	if n, err := strconv.Atoi(s); err == nil {
		if n < 1 || n > len(t.members) {
			panic("member #" + strconv.Itoa(n) + " does not exist on this tab (1–" +
				strconv.Itoa(len(t.members)) + ")")
		}
		return n - 1
	}
	if i := t.memberIndex(address(s)); i >= 0 {
		return i
	}
	panic("not a member of this tab: " + s)
}

// parseSplit turns "" or "#1,#2:2,#4" into stored, apportioned shares.
func (t *tab) parseSplit(split string, amount int64) []share {
	var idx []int
	var weights []int64
	if strings.TrimSpace(split) == "" {
		for i := range t.members {
			idx = append(idx, i)
			weights = append(weights, 1)
		}
	} else {
		seen := make([]bool, len(t.members))
		for _, part := range splitCSV(split) {
			who, weight := part, int64(1)
			if j := strings.LastIndex(part, ":"); j >= 0 {
				w, err := strconv.ParseInt(strings.TrimSpace(part[j+1:]), 10, 64)
				if err != nil || w < 1 || w > MaxWeight {
					panic("bad weight in split entry \"" + part + "\" (1–" + strconv.Itoa(MaxWeight) + ")")
				}
				who, weight = part[:j], w
			}
			i := t.resolveMember(who)
			if seen[i] {
				panic("member #" + strconv.Itoa(i+1) + " appears twice in the split — use a weight instead")
			}
			seen[i] = true
			idx = append(idx, i)
			weights = append(weights, weight)
		}
		if len(idx) == 0 {
			panic("split must name at least one member")
		}
	}
	amounts := apportion(amount, weights)
	shares := make([]share, len(idx))
	for k := range idx {
		shares[k] = share{member: idx[k], weight: weights[k], amount: amounts[k]}
	}
	return shares
}

// ledger folds the full history into per-member totals. Balances are
// always derived, never stored, so there is no cached number that
// can drift away from the ledger it claims to summarise.
//
//	net = fronted − shares + settlementsPaid − settlementsReceived
func (t *tab) ledger() (nets, fronted, shareTotals, settlementNets []int64) {
	n := len(t.members)
	nets = make([]int64, n)
	fronted = make([]int64, n)
	shareTotals = make([]int64, n)
	settlementNets = make([]int64, n)
	for _, e := range t.expenses {
		if e.voided {
			continue
		}
		fronted[e.payer] += e.amount
		for _, s := range e.shares {
			shareTotals[s.member] += s.amount
		}
	}
	for _, s := range t.settlements {
		settlementNets[s.from] += s.amount
		settlementNets[s.to] -= s.amount
	}
	for i := 0; i < n; i++ {
		nets[i] = fronted[i] - shareTotals[i] + settlementNets[i]
	}
	return
}

func (t *tab) nets() []int64 {
	nets, _, _, _ := t.ledger()
	return nets
}

// obligations counts the individual "X owes Y for Z" facts inside a
// tab — the number of payments a naive settle-every-expense approach
// would need, and therefore the honest denominator for "the plan
// saved you N transfers".
func (t *tab) obligations() int {
	count := 0
	for _, e := range t.expenses {
		if e.voided {
			continue
		}
		for _, s := range e.shares {
			if s.member != e.payer && s.amount > 0 {
				count++
			}
		}
	}
	return count
}

func (t *tab) label(i int) string {
	if t.members[i].name != "" {
		return mdEscape(t.members[i].name)
	}
	return "member #" + strconv.Itoa(i+1)
}

type stats struct {
	tabs, expenses, settlements int
	volume, settled             int64
}

func realmStats() stats {
	s := stats{tabs: len(tabs)}
	for _, t := range tabs {
		for _, e := range t.expenses {
			if !e.voided {
				s.expenses++
				s.volume += e.amount
			}
		}
		for _, p := range t.settlements {
			s.settlements++
			s.settled += p.amount
		}
	}
	return s
}

func csvField(s string) string {
	if strings.ContainsAny(s, ",\"\n") {
		return "\"" + strings.ReplaceAll(s, "\"", "\"\"") + "\""
	}
	return s
}
