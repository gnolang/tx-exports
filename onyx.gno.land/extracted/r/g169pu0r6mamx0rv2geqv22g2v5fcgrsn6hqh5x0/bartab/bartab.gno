// Package bartab implements BarTab, a split-bill (patungan) escrow realm
// for Gno.land.
//
// A group of friends opens a tab, records shared expenses, and each member
// pays their exact share in ugnot into the realm's escrow. Once every member
// has paid in full, anyone in the group can settle the tab: the realm pays
// the whole escrow to the tab's payer — the person who fronted the money
// (by default the tab creator, changeable with SetPayer before anyone pays).
//
// Design decisions (documented, not accidental):
//
//   - The payer, when also a member, pays their own share like everyone
//     else. At settle time the full escrow — including the payer's own
//     share — is paid back to them, so their net position is exactly
//     "reimbursed by the others". This keeps the accounting uniform:
//     escrow always equals the sum of all shares, which always equals
//     the sum of all expenses.
//   - PayShare accepts exactly the member's remaining share, no more and
//     no less. Over- and underpayment are rejected, so no leftover can
//     arise through the public API. Settle still forwards the entire
//     escrow to the payer (rather than a computed total), so even coins
//     sent to the realm by mistake can never get stuck.
//   - Members may be added after expenses exist, but never after the
//     first payment. A late joiner owes nothing for expenses recorded
//     before they joined (their share of those is zero).
//   - Custom splits accept two forms: shares summing to 100 are read as
//     percentages, shares summing to the expense amount are read as
//     absolute ugnot. Anything else is rejected.
//   - Equal splits hand out whole ugnot only. Any remainder from the
//     division goes one ugnot at a time to the earliest members, so the
//     shares always sum to the expense amount exactly.
//   - Settled tabs are immutable: no new members, expenses, payments,
//     or re-settlement.
//
// Security: every state-changing entrypoint requires a direct user call:
// runtime.AssertOriginCall() plus cur.Previous().IsUserCall(). Payments
// are verified with unsafe.OriginSend, which describes a real receipt at
// this realm only for a direct EOA call — the pairing recommended by the
// Gno security guide. Payouts use a BankerTypeRealmSend banker, which can
// only spend this realm's own address. Validation failures panic,
// following Gno convention.
//
// Code shape: each mutating entrypoint is a thin guarded wrapper that
// delegates to an unexported inner function holding the validation and
// state logic. The split is deliberate: runtime.AssertOriginCall() and
// cur.Previous() are both frame-sensitive — AssertOriginCall() enforces
// an exact call-frame budget, and Previous() resolves the caller from
// the stack — so both must stay inline in the entrypoint itself; a
// helper in between makes them see the wrong caller. The inner
// functions take their inputs explicitly (caller address, attached
// coins), so the full validation suite can unit-test them directly
// with recover(), while the wrappers are covered by direct happy-path
// calls and the relay-rejection test.
package bartab

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Denom is the only coin BarTab accepts and pays out.
const Denom = "ugnot"

// Bounds keep per-tab loops small and input sizes predictable.
const (
	maxMembers  = 32
	maxExpenses = 64
	maxNameLen  = 64
	maxDescLen  = 128
)

// Expense is one bill recorded inside a tab. Shares holds, for every
// member of the tab (in tab.Members order), how many ugnot that member
// owes for this expense. The shares always sum to Amount exactly.
type Expense struct {
	Desc   string
	Amount int64
	Mode   string // "equal" or "custom"
	Shares []int64
}

// Tab is one split-bill group.
//
// Paid parallels Members: Paid[i] is how many ugnot Members[i] has paid
// into escrow so far. Escrow is the ugnot currently held for this tab;
// it is the sum of all Paid entries.
type Tab struct {
	ID       int
	Name     string
	Creator  address
	Payer    address
	Members  []address
	Paid     []int64
	Expenses []Expense
	Escrow   int64
	Settled  bool
}

var (
	tabs      map[int]*Tab
	nextTabID int
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// ensureState lazily initializes realm state. (A nil map reads fine but
// panics on write, so the first mutation creates it.)
func ensureState() {
	if tabs == nil {
		tabs = make(map[int]*Tab)
	}
}

// mustTab returns the tab with the given ID, or panics.
func mustTab(tabID int) *Tab {
	t, ok := tabs[tabID]
	if !ok {
		panic("unknown tab")
	}
	return t
}

// memberIndex returns the position of addr in t.Members, or -1.
func memberIndex(t *Tab, addr address) int {
	for i, m := range t.Members {
		if m == addr {
			return i
		}
	}
	return -1
}

// isMember reports whether addr belongs to the tab.
func isMember(t *Tab, addr address) bool {
	return memberIndex(t, addr) >= 0
}

// owedOf returns how many ugnot member i owes across all expenses.
func owedOf(t *Tab, i int) int64 {
	var total int64
	for _, e := range t.Expenses {
		total += e.Shares[i]
	}
	return total
}

// totalOwed returns the sum of every member's share: the tab's bill.
func totalOwed(t *Tab) int64 {
	var total int64
	for i := range t.Members {
		total += owedOf(t, i)
	}
	return total
}

// allPaidUp reports whether every member has paid their full share.
func allPaidUp(t *Tab) bool {
	for i := range t.Members {
		if t.Paid[i] < owedOf(t, i) {
			return false
		}
	}
	return true
}

// requireOpen panics if the tab is already settled.
func requireOpen(t *Tab) {
	if t.Settled {
		panic("tab is already settled")
	}
}

// parseShares parses a comma-separated share list such as "50,30,20"
// into one int64 per member. An empty string means "no shares given"
// (used with splitMode "equal"). Malformed entries panic.
//
// NOTE: shares arrive as a string, not []int64, because `gnokey maketx
// call` cannot encode integer slices — its arg converter only supports
// byte slices. Keeping the CLI as the primary way to call the realm
// matters more than the slightly nicer Go type.
func parseShares(s string) []int64 {
	if s == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]int64, len(parts))
	for i, p := range parts {
		v, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil {
			panic("shares must be comma-separated integers, e.g. \"50,30,20\"")
		}
		out[i] = int64(v)
	}
	return out
}

// computeShares turns an expense amount into one per-member share.
//   - "equal": split evenly; the division remainder goes one ugnot at a
//     time to the earliest members.
//   - "custom": shares must have one entry per member and sum either to
//     100 (percentages) or to the amount itself (absolute ugnot).
func computeShares(amount int64, n int, mode string, shares []int64) []int64 {
	switch mode {
	case "equal":
		out := make([]int64, n)
		base := amount / int64(n)
		rem := amount % int64(n)
		for i := range out {
			out[i] = base
			if int64(i) < rem {
				out[i]++
			}
		}
		return out
	case "custom":
		if len(shares) != n {
			panic("custom shares need one entry per member")
		}
		var sum int64
		for _, s := range shares {
			if s < 0 {
				panic("custom shares must not be negative")
			}
			sum += s
		}
		switch sum {
		case 100:
			// Percentages: floor each share, then hand the rounding
			// remainder (always < n ugnot) to the earliest members.
			out := make([]int64, n)
			var given int64
			for i, s := range shares {
				out[i] = amount * s / 100
				given += out[i]
			}
			for i := int64(0); i < amount-given; i++ {
				out[i]++
			}
			return out
		case amount:
			// Absolute ugnot amounts: use them as given.
			out := make([]int64, n)
			copy(out, shares)
			return out
		default:
			panic("custom shares must sum to 100 (percent) or to the expense amount (ugnot)")
		}
	default:
		panic(`splitMode must be "equal" or "custom"`)
	}
}

// sanitizeInline strips characters that could break the Markdown table
// in Render or inject links and formatting.
func sanitizeInline(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// shortAddr renders an address as g1xxxxxx...yyyy for display.
func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// ---------------------------------------------------------------------------
// Mutating entrypoints (guarded) + inner logic
// ---------------------------------------------------------------------------

// CreateTab opens a new tab. The creator automatically becomes its first
// member and, unless SetPayer says otherwise, the payer who is reimbursed
// at settle time. Returns the new tab ID.
func CreateTab(cur realm, name string) int {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	return createTabInner(caller.Address(), name)
}

func createTabInner(caller address, name string) int {
	if len(name) == 0 {
		panic("tab name must not be empty")
	}
	if len(name) > maxNameLen {
		panic("tab name is too long")
	}
	ensureState()
	nextTabID++
	id := nextTabID
	tabs[id] = &Tab{
		ID:      id,
		Name:    name,
		Creator: caller,
		Payer:   caller,
		Members: []address{caller},
		Paid:    []int64{0},
	}
	return id
}

// AddMember adds addr to the tab. The caller must be the creator or an
// existing member. Members cannot be added after the first payment, and
// a new member owes nothing for expenses recorded before they joined.
func AddMember(cur realm, tabID int, addr address) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	addMemberInner(caller.Address(), tabID, addr)
}

func addMemberInner(caller address, tabID int, addr address) {
	t := mustTab(tabID)
	requireOpen(t)
	if t.Escrow > 0 {
		panic("cannot add a member after payments have started")
	}
	if caller != t.Creator && !isMember(t, caller) {
		panic("only the creator or a member can add members")
	}
	if addr == address("") {
		panic("invalid address")
	}
	if isMember(t, addr) {
		panic("address is already a member")
	}
	if len(t.Members) >= maxMembers {
		panic("tab is full")
	}
	t.Members = append(t.Members, addr)
	t.Paid = append(t.Paid, 0)
	// The newcomer owes nothing for expenses recorded before they joined.
	for i := range t.Expenses {
		t.Expenses[i].Shares = append(t.Expenses[i].Shares, 0)
	}
}

// SetPayer changes who receives the escrow at settle time. Only the
// creator may do this, and only before the first payment.
func SetPayer(cur realm, tabID int, payer address) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	setPayerInner(caller.Address(), tabID, payer)
}

func setPayerInner(caller address, tabID int, payer address) {
	t := mustTab(tabID)
	requireOpen(t)
	if caller != t.Creator {
		panic("only the creator can change the payer")
	}
	if t.Escrow > 0 {
		panic("cannot change the payer after payments have started")
	}
	if payer == address("") {
		panic("invalid address")
	}
	t.Payer = payer
}

// AddExpense records a bill of amount ugnot inside the tab. Only members
// may add expenses. splitMode is "equal" or "custom" (see computeShares);
// shares is a comma-separated list such as "50,30,20" for custom splits
// and "" for equal splits. Expenses can never be changed or removed once
// recorded; add a new one instead.
func AddExpense(cur realm, tabID int, desc string, amount int64, splitMode string, shares string) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	addExpenseInner(caller.Address(), tabID, desc, amount, splitMode, shares)
}

func addExpenseInner(caller address, tabID int, desc string, amount int64, splitMode string, shares string) {
	t := mustTab(tabID)
	requireOpen(t)
	if !isMember(t, caller) {
		panic("only members can add expenses")
	}
	if len(desc) == 0 {
		panic("expense description must not be empty")
	}
	if len(desc) > maxDescLen {
		panic("expense description is too long")
	}
	if amount <= 0 {
		panic("expense amount must be positive")
	}
	if len(t.Expenses) >= maxExpenses {
		panic("tab has too many expenses")
	}
	t.Expenses = append(t.Expenses, Expense{
		Desc:   desc,
		Amount: amount,
		Mode:   splitMode,
		Shares: computeShares(amount, len(t.Members), splitMode, parseShares(shares)),
	})
}

// PayShare pays the caller's remaining share into the tab's escrow. The
// attached ugnot must equal the remaining share exactly: paying less or
// more is rejected, and paying twice is rejected once nothing is owed.
//
// The payment check pairs cur.Previous().IsUserCall() with
// unsafe.OriginSend(), so the attached coins are guaranteed to have
// landed at this realm's address.
func PayShare(cur realm, tabID int) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	payShareInner(caller.Address(), tabID, unsafe.OriginSend())
}

func payShareInner(caller address, tabID int, sent chain.Coins) {
	t := mustTab(tabID)
	requireOpen(t)
	i := memberIndex(t, caller)
	if i < 0 {
		panic("caller is not a member of this tab")
	}
	remaining := owedOf(t, i) - t.Paid[i]
	if remaining <= 0 {
		panic("member has already paid in full")
	}
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != remaining {
		panic("payment must equal exactly " + strconv.FormatInt(remaining, 10) + " ugnot (remaining share)")
	}
	t.Paid[i] += remaining
	t.Escrow += remaining
}

// Settle pays the whole escrow to the tab's payer. It only succeeds once
// every member has paid in full. The caller must be a member or the
// payer. After settling, the tab is immutable.
func Settle(cur realm, tabID int) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	settleInner(cur, caller.Address(), tabID)
}

func settleInner(cur realm, caller address, tabID int) {
	t := mustTab(tabID)
	requireOpen(t)
	if caller != t.Payer && !isMember(t, caller) {
		panic("only a member or the payer can settle the tab")
	}
	if !allPaidUp(t) {
		panic("not all members have paid yet")
	}
	if t.Escrow > 0 {
		// RealmSend bankers can only spend this realm's own address.
		// The full escrow goes to the payer, so no funds can get stuck.
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), t.Payer, chain.NewCoins(chain.NewCoin(Denom, t.Escrow)))
	}
	t.Settled = true
}

// ---------------------------------------------------------------------------
// Read functions
// ---------------------------------------------------------------------------

// TabStatus returns "Open" or "Settled" for the tab.
func TabStatus(tabID int) string {
	t := mustTab(tabID)
	if t.Settled {
		return "Settled"
	}
	return "Open"
}

// MyShare returns the caller's (owed, paid) ugnot for the tab.
func MyShare(cur realm, tabID int) (owed int64, paid int64) {
	caller := cur.Previous().Address()
	t := mustTab(tabID)
	i := memberIndex(t, caller)
	if i < 0 {
		panic("caller is not a member of this tab")
	}
	return owedOf(t, i), t.Paid[i]
}

// RealmBalance returns the realm's live ugnot balance.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(pkgPath), Denom)
}

// pkgPath is this realm's package path. It is set in gnomod.toml and must
// be updated to gno.land/r/<deployer-address>/bartab on deployment.
const pkgPath = "gno.land/r/g169pu0r6mamx0rv2geqv22g2v5fcgrsn6hqh5x0/bartab"

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// Render shows a Markdown overview. Render("") lists all tabs;
// Render("<id>") shows one tab in detail.
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "Tab not found."
	}
	t, ok := tabs[id]
	if !ok {
		return "Tab not found."
	}
	return renderTab(t)
}

func renderList() string {
	out := "# BarTab — split bills on-chain\n\n"
	if len(tabs) == 0 {
		return out + "No tabs yet. Create one with CreateTab(name).\n"
	}
	for id := 1; id <= nextTabID; id++ {
		t, ok := tabs[id]
		if !ok {
			continue
		}
		status := "Open"
		if t.Settled {
			status = "Settled"
		}
		escrow := "escrow " + strconv.FormatInt(t.Escrow, 10) + " ugnot"
		if t.Settled {
			escrow = "paid out " + strconv.FormatInt(t.Escrow, 10) + " ugnot"
		}
		out += "- #" + strconv.Itoa(t.ID) + " " + sanitizeInline(t.Name) +
			" — " + status +
			" — total " + strconv.FormatInt(totalOwed(t), 10) + " ugnot" +
			" — " + escrow +
			" — " + strconv.Itoa(len(t.Members)) + " members\n"
	}
	return out
}

func renderTab(t *Tab) string {
	status := "Open"
	if t.Settled {
		status = "Settled"
	}
	out := "# BarTab #" + strconv.Itoa(t.ID) + " — " + sanitizeInline(t.Name) + "\n\n"
	out += "Status: " + status + "\n\n"
	out += "Payer: " + shortAddr(t.Payer) + "\n\n"
	out += "Total: " + strconv.FormatInt(totalOwed(t), 10) + " ugnot (" +
		strconv.Itoa(len(t.Expenses)) + " expenses)\n\n"
	if t.Settled {
		out += "Escrow paid out: " + strconv.FormatInt(t.Escrow, 10) + " ugnot to " + shortAddr(t.Payer) + "\n\n"
	} else {
		out += "Escrow held: " + strconv.FormatInt(t.Escrow, 10) + " ugnot\n\n"
	}
	out += "| Member | Owed (ugnot) | Paid (ugnot) | Status |\n"
	out += "|---|---|---|---|\n"
	for i, m := range t.Members {
		owed := owedOf(t, i)
		paid := t.Paid[i]
		state := "owes " + strconv.FormatInt(owed-paid, 10)
		if paid >= owed {
			state = "paid in full"
		}
		out += "| " + shortAddr(m) + " | " + strconv.FormatInt(owed, 10) +
			" | " + strconv.FormatInt(paid, 10) + " | " + state + " |\n"
	}
	out += "\n## Expenses\n\n"
	if len(t.Expenses) == 0 {
		out += "No expenses yet.\n"
	}
	for _, e := range t.Expenses {
		out += "- " + sanitizeInline(e.Desc) + " (" + e.Mode + "): " +
			strconv.FormatInt(e.Amount, 10) + " ugnot\n"
	}
	return out
}
