// TabZero — a shared-expense ledger that stores only what people actually paid,
// and derives who owes whom on every read.
//
// The interesting part of splitting a bill is not the bookkeeping, it is the
// arithmetic that follows: money must not be created or destroyed when an
// amount does not divide evenly, and a group of N people should not need N²
// payments to square up. This realm keeps expenses and nothing else — no stored
// balance, no stored settlement, no mutable running total that could drift from
// the receipts that produced it.
//
// Three things it computes rather than remembers:
//
//   - each member's net position (paid − share), recomputed from the expense
//     list on every read;
//   - the integer remainder of an uneven split, assigned by address order so
//     that the shares of an expense always sum back to the expense exactly;
//   - a settlement plan that clears every position with at most N−1 transfers,
//     made by repeatedly matching the largest debtor against the largest
//     creditor, with address order as the tie-break.
//
// A group's owner controls membership only. Any member may record an expense,
// but the payer is always the calling address, never a self-declared field.
package tabzero

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Expense is one receipt: who paid, how much, and which members share it.
// Among is stored sorted by address so the remainder rule does not depend on
// the order the caller happened to type the names in.
type Expense struct {
	ID     int
	PaidBy string
	Amount int64
	Note   string
	Among  []string
	Height int64
}

// Group is one ledger. Members is kept sorted by address; that ordering is what
// makes the remainder rule and the settlement plan deterministic.
type Group struct {
	Slug     string
	Title    string
	Owner    string
	Members  []string
	Expenses []*Expense
	nextID   int
}

// Balance is one member's derived position: what they paid, what they owe, and
// the net of the two. Positive net = the group owes them.
type Balance struct {
	Addr string
	Paid int64
	Owed int64
	Net  int64
}

// Transfer is one payment in the settlement plan.
type Transfer struct {
	From   string
	To     string
	Amount int64
}

var (
	groups  []*Group
	groupBy = map[string]*Group{}
)

const (
	maxSlugLen     = 32
	maxTitleLen    = 120
	maxNoteLen     = 140
	maxMembers     = 32
	maxExpenses    = 200
	maxGroups      = 50
	maxAmount      = int64(1_000_000_000) // 1e9 minor units per single expense
	renderExpenses = 12
)

// NewGroup creates an empty ledger whose owner is the caller. The owner is also
// its first member, so a group can never exist with nobody able to pay.
func NewGroup(cur realm, slug, title string) {
	newGroup(cur.Previous().Address().String(), slug, title)
}

// newGroup is the caller-free core of NewGroup: the owner arrives as a plain
// address, so the rule "owner is whoever called" is unit-testable without a VM.
func newGroup(owner, slug, title string) {
	if msg := checkSlug(slug); msg != "" {
		panic(msg)
	}
	t := strings.TrimSpace(title)
	if t == "" || len(t) > maxTitleLen {
		panic("tabzero: title must be 1..120 bytes")
	}
	if _, ok := groupBy[slug]; ok {
		panic("tabzero: group already exists: " + slug)
	}
	if len(groups) >= maxGroups {
		panic("tabzero: group cap reached")
	}
	g := &Group{Slug: slug, Title: t, Owner: owner, Members: []string{owner}, nextID: 1}
	groups = append(groups, g)
	groupBy[slug] = g
}

// AddMember adds addr to the ledger. Owner only. The address is validated as a
// bech32 g1 address rather than trusted, and a duplicate is rejected instead of
// silently collapsing, because a duplicate would quietly change how a past
// expense divides.
func AddMember(cur realm, slug, addr string) {
	addMember(mustGroup(slug), cur.Previous().Address().String(), addr)
}

// addMember is the caller-free core of AddMember.
func addMember(g *Group, caller, addr string) {
	mustOwner(g, caller)
	a := address(strings.TrimSpace(addr))
	if !a.IsValid() {
		panic("tabzero: member must be a valid g1 address")
	}
	s := a.String()
	if i := memberIndex(g, s); i >= 0 {
		panic("tabzero: already a member: " + s)
	}
	if len(g.Members) >= maxMembers {
		panic("tabzero: member cap reached")
	}
	g.Members = insertSorted(g.Members, s)
}

// AddExpense records that the caller paid amount across the members named in
// among, split equally with the remainder assigned in address order.
//
// among is a comma-separated address list, or "" / "all" for every current
// member. It is a string because a MsgCall argument is text; parsing it here
// gives malformed input a named error instead of a VM decode failure.
func AddExpense(cur realm, slug, amount, note, among string) int {
	return addExpense(mustGroup(slug), cur.Previous().Address().String(), amount, note, among)
}

// addExpense is the caller-free core of AddExpense: the payer is a parameter,
// which is exactly the one thing the transaction wrapper decides.
func addExpense(g *Group, payer, amount, note, among string) int {
	if memberIndex(g, payer) < 0 {
		panic("tabzero: caller is not a member of " + g.Slug)
	}
	amt, err := strconv.ParseInt(strings.TrimSpace(amount), 10, 64)
	if err != nil {
		panic("tabzero: amount must be a base-10 integer")
	}
	if amt <= 0 || amt > maxAmount {
		panic("tabzero: amount must be 1..1000000000")
	}
	n := strings.TrimSpace(note)
	if n == "" || len(n) > maxNoteLen {
		panic("tabzero: note must be 1..140 bytes")
	}
	sharers, msg := parseAmong(g, among)
	if msg != "" {
		panic(msg)
	}
	if len(g.Expenses) >= maxExpenses {
		panic("tabzero: expense cap reached")
	}
	id := g.nextID
	g.nextID++
	g.Expenses = append(g.Expenses, &Expense{
		ID:     id,
		PaidBy: payer,
		Amount: amt,
		Note:   n,
		Among:  sharers,
		Height: runtime.ChainHeight(),
	})
	return id
}

// NetBalances derives every member's position from the expense list. The sum of
// Net over all members is always exactly zero: every unit paid is a unit owed.
func NetBalances(slug string) []Balance {
	g := mustGroup(slug)
	paid := make([]int64, len(g.Members))
	owed := make([]int64, len(g.Members))
	for _, e := range g.Expenses {
		if i := memberIndex(g, e.PaidBy); i >= 0 {
			paid[i] += e.Amount
		}
		for addr, share := range SplitShares(e.Amount, e.Among) {
			if i := memberIndex(g, addr); i >= 0 {
				owed[i] += share
			}
		}
	}
	out := make([]Balance, len(g.Members))
	for i, addr := range g.Members {
		out[i] = Balance{Addr: addr, Paid: paid[i], Owed: owed[i], Net: paid[i] - owed[i]}
	}
	return out
}

// SettlePlan clears every position with at most N−1 transfers. It is greedy:
// match the largest debtor to the largest creditor, move the smaller of the two,
// repeat. Ties break on address order, so the plan is a pure function of the
// balances — two readers of the same state get the same plan.
func SettlePlan(slug string) []Transfer {
	return PlanTransfers(NetBalances(slug))
}

// SplitShares divides amount across among, giving the remainder one unit each to
// the first addresses in sorted order. Returns addr -> share; the shares sum to
// amount for any amount > 0 and any non-empty among.
func SplitShares(amount int64, among []string) map[string]int64 {
	out := make(map[string]int64, len(among))
	if len(among) == 0 || amount <= 0 {
		return out
	}
	// Sort a copy: the remainder must fall on the same people no matter what
	// order the caller typed the split in.
	order := append([]string{}, among...)
	for i := 1; i < len(order); i++ {
		for j := i; j > 0 && order[j] < order[j-1]; j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	base := amount / int64(len(order))
	rem := amount % int64(len(order))
	for i, addr := range order {
		s := base
		if int64(i) < rem {
			s++
		}
		out[addr] = s
	}
	return out
}

// PlanTransfers turns balances into a transfer list. Pure: no storage, no clock.
func PlanTransfers(bs []Balance) []Transfer {
	// work on copies so the caller's slice is untouched
	net := make([]int64, len(bs))
	addrs := make([]string, len(bs))
	for i, b := range bs {
		net[i] = b.Net
		addrs[i] = b.Addr
	}
	var out []Transfer
	for {
		di, ci := -1, -1
		for i, v := range net {
			if v < 0 && (di < 0 || v < net[di] || (v == net[di] && addrs[i] < addrs[di])) {
				di = i
			}
			if v > 0 && (ci < 0 || v > net[ci] || (v == net[ci] && addrs[i] < addrs[ci])) {
				ci = i
			}
		}
		if di < 0 || ci < 0 {
			return out
		}
		amt := -net[di]
		if net[ci] < amt {
			amt = net[ci]
		}
		net[di] += amt
		net[ci] -= amt
		out = append(out, Transfer{From: addrs[di], To: addrs[ci], Amount: amt})
	}
}

// GroupCount, MemberCount and ExpenseCount are the cheap counters a reader or a
// client uses to confirm a write landed.
func GroupCount() int { return len(groups) }

func MemberCount(slug string) int { return len(mustGroup(slug).Members) }

func ExpenseCount(slug string) int { return len(mustGroup(slug).Expenses) }

// SumExpenses is the group's total spend — money conservation says it always
// equals the sum of every Paid column and of every Owed column.
func SumExpenses(slug string) int64 {
	g := mustGroup(slug)
	var t int64
	for _, e := range g.Expenses {
		t += e.Amount
	}
	return t
}

// Render draws the group index, or one group when path names it.
func Render(path string) string {
	var b strings.Builder
	p := strings.Trim(path, "/")
	if p == "" {
		b.WriteString("# TabZero\n\n")
		b.WriteString("A shared-expense ledger for a group of people. Record what each person ")
		b.WriteString("paid; the realm derives who owes whom, and a settlement plan that clears ")
		b.WriteString("the group in at most N−1 transfers. Balances are never stored — they are ")
		b.WriteString("recomputed from the receipts on every read.\n\n")
		b.WriteString("```\nNewGroup(cur realm, slug, title string)\n")
		b.WriteString("AddMember(cur realm, slug, addr string)\n")
		b.WriteString("AddExpense(cur realm, slug, amount, note, among string) int\n")
		b.WriteString("NetBalances(slug string) []Balance\n")
		b.WriteString("SettlePlan(slug string) []Transfer\n```\n\n")
		if len(groups) == 0 {
			b.WriteString("_No groups yet._\n")
			return b.String()
		}
		b.WriteString("| Group | Title | Members | Expenses | Total |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for _, g := range groups {
			b.WriteString("| [" + g.Slug + "](/r/" + curPath() + "/" + g.Slug + ") | " +
				escape(g.Title) + " | " + strconv.Itoa(len(g.Members)) + " | " +
				strconv.Itoa(len(g.Expenses)) + " | " + strconv.FormatInt(SumExpenses(g.Slug), 10) + " |\n")
		}
		return b.String()
	}

	g, ok := groupBy[p]
	if !ok {
		return "# TabZero\n\n_No such group: " + escape(p) + "_\n"
	}
	b.WriteString("# " + escape(g.Title) + "\n\n")
	b.WriteString("- **Group:** `" + g.Slug + "`\n")
	b.WriteString("- **Opened by:** `" + g.Owner + "`\n")
	b.WriteString("- **Members:** " + strconv.Itoa(len(g.Members)) + "\n")
	b.WriteString("- **Expenses:** " + strconv.Itoa(len(g.Expenses)) + "\n")
	b.WriteString("- **Total spent:** " + strconv.FormatInt(SumExpenses(g.Slug), 10) + "\n\n")

	b.WriteString("## Members\n\n| # | Address |\n| --- | --- |\n")
	for i, m := range g.Members {
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + m + "` |\n")
	}
	b.WriteString("\n## Expenses\n\n")
	if len(g.Expenses) == 0 {
		b.WriteString("_Nothing recorded yet._\n\n")
	} else {
		b.WriteString("| # | Paid by | Amount | Split across | Note | Block |\n| --- | --- | --- | --- | --- | --- |\n")
		shown := g.Expenses
		if len(shown) > renderExpenses {
			shown = shown[len(shown)-renderExpenses:]
		}
		for _, e := range shown {
			b.WriteString("| " + strconv.Itoa(e.ID) + " | `" + short(e.PaidBy) + "` | " +
				strconv.FormatInt(e.Amount, 10) + " | " + strconv.Itoa(len(e.Among)) +
				" member(s) | " + escape(e.Note) + " | " + strconv.FormatInt(e.Height, 10) + " |\n")
		}
		b.WriteString("\n")
	}

	bs := NetBalances(g.Slug)
	b.WriteString("## Balances (derived, not stored)\n\n")
	b.WriteString("| Member | Paid | Share | Net |\n| --- | --- | --- | --- |\n")
	var zero int64
	for _, x := range bs {
		zero += x.Net
		sign := ""
		if x.Net > 0 {
			sign = "+"
		}
		b.WriteString("| `" + short(x.Addr) + "` | " + strconv.FormatInt(x.Paid, 10) + " | " +
			strconv.FormatInt(x.Owed, 10) + " | " + sign + strconv.FormatInt(x.Net, 10) + " |\n")
	}
	b.WriteString("\nSum of net positions: " + strconv.FormatInt(zero, 10) + " (always zero)\n\n")

	plan := PlanTransfers(bs)
	b.WriteString("## Settlement plan\n\n")
	if len(plan) == 0 {
		b.WriteString("_Everyone is square: no transfers needed._\n")
	} else {
		b.WriteString(strconv.Itoa(len(plan)) + " transfer(s) clear the group " +
			"(at most N−1 = " + strconv.Itoa(len(g.Members)-1) + "):\n\n")
		b.WriteString("| From | To | Amount |\n| --- | --- | --- |\n")
		var moved int64
		for _, t := range plan {
			moved += t.Amount
			b.WriteString("| `" + short(t.From) + "` | `" + short(t.To) + "` | " +
				strconv.FormatInt(t.Amount, 10) + " |\n")
		}
		b.WriteString("\nTotal moved: " + strconv.FormatInt(moved, 10) + "\n")
	}
	return b.String()
}

func mustGroup(slug string) *Group {
	g, ok := groupBy[slug]
	if !ok {
		panic("tabzero: no such group: " + slug)
	}
	return g
}

func mustOwner(g *Group, caller string) {
	if g.Owner != caller {
		panic("tabzero: caller is not the group owner")
	}
}

func memberIndex(g *Group, addr string) int {
	for i, m := range g.Members {
		if m == addr {
			return i
		}
	}
	return -1
}

// insertSorted keeps Members in address order; the slice is at most 32 long, so
// an insertion is cheaper than importing a sort and stable by construction.
func insertSorted(list []string, s string) []string {
	out := make([]string, 0, len(list)+1)
	placed := false
	for _, v := range list {
		if !placed && s < v {
			out = append(out, s)
			placed = true
		}
		out = append(out, v)
	}
	if !placed {
		out = append(out, s)
	}
	return out
}

// parseAmong resolves the among argument to a sorted, de-duplicated member list.
func parseAmong(g *Group, among string) ([]string, string) {
	a := strings.TrimSpace(among)
	if a == "" || a == "all" {
		return append([]string{}, g.Members...), ""
	}
	var out []string
	for _, raw := range strings.Split(a, ",") {
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		addr := address(s)
		if !addr.IsValid() {
			return nil, "tabzero: split address is not a valid g1 address: " + s
		}
		if memberIndex(g, addr.String()) < 0 {
			return nil, "tabzero: not a member: " + addr.String()
		}
		if containsStr(out, addr.String()) {
			return nil, "tabzero: duplicate address in split: " + addr.String()
		}
		out = insertSorted(out, addr.String())
	}
	if len(out) == 0 {
		return nil, "tabzero: split must name at least one member"
	}
	return out, ""
}

func containsStr(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}

func checkSlug(slug string) string {
	if len(slug) == 0 || len(slug) > maxSlugLen {
		return "tabzero: slug must be 1..32 bytes"
	}
	for _, c := range slug {
		ok := (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-'
		if !ok {
			return "tabzero: slug may only contain a-z, 0-9 and -"
		}
	}
	if slug[0] == '-' || slug[len(slug)-1] == '-' {
		return "tabzero: slug may not start or end with -"
	}
	return ""
}

func short(addr string) string {
	if len(addr) <= 12 {
		return addr
	}
	return addr[:10] + "…" + addr[len(addr)-4:]
}

func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ")
	return r.Replace(s)
}

// curPath is the realm's own path, so index links resolve to this deployment
// instead of a hardcoded one.
func curPath() string {
	return unsafe.CurrentRealm().PkgPath()
}
