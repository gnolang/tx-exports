// Package splittab is a shared expense tab for groups: roommates, trip
// buddies, a team lunch crew — anyone who keeps asking "who owes whom?"
//
// A creator opens a tab with a title and a currency label (for example USD
// or CNY) and is its first member. Other members join by address with a
// nickname. Any member can record an expense they paid for the group; the
// amount, in integer cents, is split equally among the members who are in
// the tab at that moment. The public board shows every expense, every
// member's balance, and a settlement plan: the shortest greedy list of
// "X pays Y" lines that zeroes everyone out.
//
// SplitTab is a record book only. It never holds, moves, or escrows coins
// or money, and the currency is just a label — there is no exchange rate
// and no payment rail. People settle outside the realm (cash, bank
// transfer, any coin) and the creditor then confirms receipt on-chain with
// ConfirmReceipt, which reduces both balances. Because only the creditor
// can confirm, a debtor cannot mark themselves paid.
package splittab

import (
	"strconv"
	"strings"

	"chain"
)

const (
	maxTitleLen    = 64
	maxCurrencyLen = 8
	minCurrencyLen = 2
	maxNicknameLen = 24
	maxDescLen     = 80
	minMembers     = 2
	maxMembersCap  = 20
	maxExpenses    = 200
	// One expense may be at most 1,000,000.00 in the tab's currency label.
	// Together with maxExpenses this keeps every sum far from overflow.
	maxAmountCents = 100000000
)

// member is one person in a tab. All amounts are integer cents.
// paid is what they spent for the group, share is what they owe for their
// part of every expense, and settledIn / settledOut are confirmed
// settlement payments received / made outside the realm.
type member struct {
	addr       address
	nickname   string
	paid       int
	share      int
	settledIn  int
	settledOut int
}

// expense is one recorded payment. Members are append-only (nobody leaves
// or is removed), so splitCount identifies the snapshot exactly: the
// expense was split among the first splitCount members in join order.
type expense struct {
	id          int
	payer       address
	description string
	amount      int // cents
	splitCount  int
}

// confirmedSettlement is a settlement payment the creditor confirmed
// receiving outside the realm.
type confirmedSettlement struct {
	from   address
	to     address
	amount int // cents
}

type tab struct {
	id          int
	title       string
	currency    string // label only, e.g. "USD"; amounts are its hundredths
	creator     address
	maxMembers  int
	closed      bool
	members     []*member // join order; index 0 is the creator
	expenses    []*expense
	settlements []*confirmedSettlement
}

// planLine is one suggested settlement payment, by member index.
type planLine struct {
	from   int
	to     int
	amount int // cents
}

var tabs []*tab

// CreateTab opens a new tab and returns its ID. The creator automatically
// becomes the first member under the given nickname. maxMembers (2-20) caps
// how many people can join. Amounts on the tab are integer cents
// (hundredths) of the currency label.
func CreateTab(cur realm, title, currency, nickname string, maxMembers int) int {
	creator := caller(cur)
	title = clean(title, maxTitleLen, "title")
	currency = cleanCurrency(currency)
	nickname = clean(nickname, maxNicknameLen, "nickname")
	if maxMembers < minMembers || maxMembers > maxMembersCap {
		panic("max members must be between 2 and 20")
	}
	t := &tab{
		id:         len(tabs) + 1,
		title:      title,
		currency:   currency,
		creator:    creator,
		maxMembers: maxMembers,
		members:    []*member{{addr: creator, nickname: nickname}},
	}
	tabs = append(tabs, t)
	chain.Emit("TabCreated", "tab", strconv.Itoa(t.id), "title", t.title, "currency", t.currency)
	return t.id
}

// JoinTab adds the caller to a tab under a nickname and returns their
// 1-based place in join order. Nicknames must be unique within a tab
// (case-insensitive) so the settlement plan is never ambiguous. Joining is
// not retroactive: earlier expenses stay split among the members who were
// present when they were recorded.
func JoinTab(cur realm, tabID int, nickname string) int {
	addr := caller(cur)
	t := mustTab(tabID)
	if t.closed {
		panic("tab is closed")
	}
	nickname = clean(nickname, maxNicknameLen, "nickname")
	if m, _ := findMember(t, addr); m != nil {
		panic("you are already a member of this tab")
	}
	if len(t.members) >= t.maxMembers {
		panic("tab is full")
	}
	for _, m := range t.members {
		if strings.EqualFold(m.nickname, nickname) {
			panic("nickname is already taken in this tab")
		}
	}
	t.members = append(t.members, &member{addr: addr, nickname: nickname})
	chain.Emit("MemberJoined", "tab", strconv.Itoa(t.id), "member", addr.String(), "nickname", nickname)
	return len(t.members)
}

// AddExpense records that the caller paid amountCents for the group and
// returns the expense ID. The amount is split equally among the members in
// the tab right now (the snapshot). Integer division leaves a remainder of
// at most splitCount-1 cents; those extra cents are assigned one each to
// the first members in join order, so shares always sum to the exact
// amount. Example: 1000 cents split 3 ways is 334 / 333 / 333.
func AddExpense(cur realm, tabID int, description string, amountCents int) int {
	payerAddr := caller(cur)
	t := mustTab(tabID)
	if t.closed {
		panic("tab is closed")
	}
	payer, _ := findMember(t, payerAddr)
	if payer == nil {
		panic("only a member can add an expense")
	}
	description = clean(description, maxDescLen, "description")
	if amountCents < 1 || amountCents > maxAmountCents {
		panic("amount must be between 1 and 100000000 cents")
	}
	if len(t.expenses) >= maxExpenses {
		panic("tab has reached the expense limit; close it and open a new tab")
	}

	splitCount := len(t.members)
	base := amountCents / splitCount
	remainder := amountCents % splitCount
	payer.paid += amountCents
	for i := 0; i < splitCount; i++ {
		share := base
		if i < remainder {
			share++
		}
		t.members[i].share += share
	}
	e := &expense{
		id:          len(t.expenses) + 1,
		payer:       payerAddr,
		description: description,
		amount:      amountCents,
		splitCount:  splitCount,
	}
	t.expenses = append(t.expenses, e)
	chain.Emit("ExpenseAdded", "tab", strconv.Itoa(t.id), "expense", strconv.Itoa(e.id),
		"payer", payerAddr.String(), "amountCents", strconv.Itoa(amountCents),
		"splitCount", strconv.Itoa(splitCount))
	return e.id
}

// CloseTab freezes a tab: no new members and no new expenses. Closing is
// irreversible, so the final bill cannot change under anyone. Settlements
// can still be confirmed after closing — that is the point of closing.
// Only the creator can close.
func CloseTab(cur realm, tabID int) {
	addr := caller(cur)
	t := mustTab(tabID)
	if addr != t.creator {
		panic("only the tab creator can close it")
	}
	if t.closed {
		panic("tab is already closed")
	}
	t.closed = true
	chain.Emit("TabClosed", "tab", strconv.Itoa(t.id))
}

// ConfirmReceipt records that the caller (the creditor) received
// amountCents from the member at from, paid outside the realm. It moves
// both balances toward zero. The amount may not exceed what the caller is
// owed or what the sender owes, so a confirmation can never push anyone
// past zero or create a reverse debt. Partial confirmations are allowed.
// Works on open and closed tabs.
func ConfirmReceipt(cur realm, tabID int, from address, amountCents int) {
	creditorAddr := caller(cur)
	t := mustTab(tabID)
	if amountCents < 1 {
		panic("amount must be at least 1 cent")
	}
	if from == creditorAddr {
		panic("cannot confirm a settlement from yourself")
	}
	creditor, _ := findMember(t, creditorAddr)
	if creditor == nil {
		panic("only a member can confirm a receipt")
	}
	debtor, _ := findMember(t, from)
	if debtor == nil {
		panic("sender is not a member of this tab")
	}
	creditorNet := netOf(creditor)
	debtorNet := netOf(debtor)
	if creditorNet <= 0 {
		panic("you are not owed anything on this tab")
	}
	if debtorNet >= 0 {
		panic("that member does not owe anything on this tab")
	}
	if amountCents > creditorNet || amountCents > -debtorNet {
		panic("amount exceeds the outstanding balance")
	}
	creditor.settledIn += amountCents
	debtor.settledOut += amountCents
	t.settlements = append(t.settlements, &confirmedSettlement{
		from:   from,
		to:     creditorAddr,
		amount: amountCents,
	})
	chain.Emit("SettlementConfirmed", "tab", strconv.Itoa(t.id),
		"from", from.String(), "to", creditorAddr.String(),
		"amountCents", strconv.Itoa(amountCents))
}

// TabCount returns how many tabs exist.
func TabCount() int {
	return len(tabs)
}

// MemberCount returns how many members a tab has.
func MemberCount(tabID int) int {
	return len(mustTab(tabID).members)
}

// ExpenseCount returns how many expenses a tab has.
func ExpenseCount(tabID int) int {
	return len(mustTab(tabID).expenses)
}

// IsClosed reports whether a tab is frozen for new members and expenses.
func IsClosed(tabID int) bool {
	return mustTab(tabID).closed
}

// IsMember reports whether an address belongs to a tab.
func IsMember(tabID int, addr address) bool {
	m, _ := findMember(mustTab(tabID), addr)
	return m != nil
}

// BalanceOf returns a member's net balance in cents: positive means the
// group owes them, negative means they owe the group, zero means settled
// up. It returns 0 for a non-member; use IsMember to tell the two apart.
// All balances in a tab always sum to exactly zero.
func BalanceOf(tabID int, addr address) int {
	m, _ := findMember(mustTab(tabID), addr)
	if m == nil {
		return 0
	}
	return netOf(m)
}

// TotalSpent returns the sum of all expense amounts on a tab, in cents.
func TotalSpent(tabID int) int {
	total := 0
	for _, e := range mustTab(tabID).expenses {
		total += e.amount
	}
	return total
}

// SettlementCount returns how many payments the current settlement plan
// needs. The greedy plan never needs more than (members with a nonzero
// balance - 1) payments, and 0 means everyone is settled up.
func SettlementCount(tabID int) int {
	return len(settlementPlan(mustTab(tabID)))
}

// IsSettled reports whether every member's balance is zero.
func IsSettled(tabID int) bool {
	for _, m := range mustTab(tabID).members {
		if netOf(m) != 0 {
			return false
		}
	}
	return true
}

// Render shows the public board. With no path it lists every tab in full;
// with a tab ID as the path (for example "1") it shows only that tab.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# SplitTab\n\n")
	b.WriteString("A shared expense tab for groups. Record who paid, split it equally, ")
	b.WriteString("and see exactly who should pay whom to settle up.\n\n")
	b.WriteString("SplitTab is a record book only: it never holds, moves, or escrows coins or money. ")
	b.WriteString("Settle outside the realm, then the creditor confirms receipt with `ConfirmReceipt`.\n\n")

	path = strings.TrimPrefix(path, "/")
	if path != "" {
		id, ok := parseTabID(path)
		if !ok || id < 1 || id > len(tabs) {
			b.WriteString("Tab not found. Open the board without a tab number to see every tab.\n")
			return b.String()
		}
		b.WriteString(renderTab(tabs[id-1]))
		return b.String()
	}
	if len(tabs) == 0 {
		b.WriteString("No tabs yet. Create the first one with `CreateTab`.\n")
		return b.String()
	}
	for _, t := range tabs {
		b.WriteString(renderTab(t))
	}
	return b.String()
}

func renderTab(t *tab) string {
	var b strings.Builder
	state := "open"
	if t.closed {
		state = "closed"
	}
	b.WriteString("## #" + strconv.Itoa(t.id) + " " + escape(t.title) +
		" (" + t.currency + ") — " + state + "\n\n")
	b.WriteString("- Creator: " + escape(t.members[0].nickname) + "\n")
	b.WriteString("- Members: " + strconv.Itoa(len(t.members)) + "/" + strconv.Itoa(t.maxMembers) +
		" · Expenses: " + strconv.Itoa(len(t.expenses)) +
		" · Total spent: " + formatMoney(t.currency, TotalSpent(t.id)) + "\n\n")

	b.WriteString("**Members and balances** (net > 0: is owed, net < 0: owes)\n\n")
	for i, m := range t.members {
		net := netOf(m)
		label := "settled up"
		if net > 0 {
			label = "is owed"
		} else if net < 0 {
			label = "owes"
		}
		b.WriteString(strconv.Itoa(i+1) + ". " + escape(m.nickname) +
			" (`" + shortAddr(m.addr) + "`) — paid " + formatMoney(t.currency, m.paid) +
			", share " + formatMoney(t.currency, m.share))
		if m.settledIn > 0 || m.settledOut > 0 {
			b.WriteString(", confirmed received " + formatMoney(t.currency, m.settledIn) +
				", confirmed paid out " + formatMoney(t.currency, m.settledOut))
		}
		b.WriteString(", net " + formatSigned(t.currency, net) + " (" + label + ")\n")
	}
	b.WriteString("\n")

	b.WriteString("**Expenses**\n\n")
	if len(t.expenses) == 0 {
		b.WriteString("No expenses yet.\n")
	}
	for _, e := range t.expenses {
		payer, _ := findMember(t, e.payer)
		b.WriteString(strconv.Itoa(e.id) + ". " + escape(payer.nickname) + " paid " +
			formatMoney(t.currency, e.amount) + " — " + escape(e.description) +
			" (split " + strconv.Itoa(e.splitCount) + " ways)\n")
	}
	b.WriteString("\n")

	if len(t.settlements) > 0 {
		b.WriteString("**Confirmed settlements** (paid outside SplitTab, confirmed by the creditor)\n\n")
		for i, s := range t.settlements {
			from, _ := findMember(t, s.from)
			to, _ := findMember(t, s.to)
			b.WriteString(strconv.Itoa(i+1) + ". " + escape(from.nickname) + " -> " +
				escape(to.nickname) + " " + formatMoney(t.currency, s.amount) + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("**Settlement plan** (suggested; pay outside SplitTab, then the creditor confirms)\n\n")
	plan := settlementPlan(t)
	if len(plan) == 0 {
		b.WriteString("No settlement needed right now. Everyone is settled up.\n")
	}
	for i, line := range plan {
		b.WriteString(strconv.Itoa(i+1) + ". " + escape(t.members[line.from].nickname) +
			" pays " + escape(t.members[line.to].nickname) + " " +
			formatMoney(t.currency, line.amount) + "\n")
	}
	b.WriteString("\n")
	return b.String()
}

// netOf is the member's net balance in cents. Every expense adds its amount
// to one member's paid and the same total to the group's shares, and every
// confirmed settlement adds equally to one settledIn and one settledOut,
// so the nets of a tab always sum to exactly zero.
func netOf(m *member) int {
	return m.paid - m.share + m.settledOut - m.settledIn
}

// settlementPlan greedily matches the largest debtor with the largest
// creditor until everyone is at zero. Ties break by join order (earliest
// first), so the plan is deterministic. Each line zeroes at least one
// member and the last line zeroes two, giving at most (nonzero members - 1)
// lines. It works on a copy of the balances and never mutates the tab.
func settlementPlan(t *tab) []planLine {
	nets := make([]int, len(t.members))
	for i, m := range t.members {
		nets[i] = netOf(m)
	}
	var lines []planLine
	for {
		creditor, debtor := -1, -1
		for i, net := range nets {
			if net > 0 && (creditor == -1 || net > nets[creditor]) {
				creditor = i
			}
			if net < 0 && (debtor == -1 || net < nets[debtor]) {
				debtor = i
			}
		}
		if creditor == -1 || debtor == -1 {
			return lines
		}
		amount := nets[creditor]
		if -nets[debtor] < amount {
			amount = -nets[debtor]
		}
		lines = append(lines, planLine{from: debtor, to: creditor, amount: amount})
		nets[creditor] -= amount
		nets[debtor] += amount
	}
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	return cur.Previous().Address()
}

func mustTab(tabID int) *tab {
	if tabID < 1 || tabID > len(tabs) {
		panic("tab not found")
	}
	return tabs[tabID-1]
}

func findMember(t *tab, addr address) (*member, int) {
	for i, m := range t.members {
		if m.addr == addr {
			return m, i
		}
	}
	return nil, -1
}

func parseTabID(path string) (int, bool) {
	if path == "" {
		return 0, false
	}
	n := 0
	for i := 0; i < len(path); i++ {
		c := path[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		n = n*10 + int(c-'0')
		if n > len(tabs) {
			// Already out of range; stop before a long digit string
			// can overflow.
			return n, true
		}
	}
	return n, true
}

func clean(value string, maxLen int, label string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		panic(label + " is required")
	}
	if len(value) > maxLen {
		panic(label + " is too long")
	}
	if strings.ContainsAny(value, "\n\r\t") {
		panic(label + " must be one line")
	}
	return value
}

// cleanCurrency validates a currency label like USD or CNY. It is only a
// label: amounts are hundredths of it, with no conversion of any kind.
func cleanCurrency(value string) string {
	value = clean(value, maxCurrencyLen, "currency")
	if len(value) < minCurrencyLen {
		panic("currency label is too short")
	}
	for i := 0; i < len(value); i++ {
		c := value[i]
		isLetter := (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
		isDigit := c >= '0' && c <= '9'
		if !isLetter && !isDigit {
			panic("currency must be letters and digits only, for example USD")
		}
	}
	return value
}

func escape(value string) string {
	r := strings.NewReplacer("\\", "\\\\", "|", "\\|", "<", "&lt;", ">", "&gt;",
		"#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`",
		"[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)")
	return r.Replace(value)
}

// formatMoney renders integer cents as "USD 12.34" (negative: "-USD 3.05").
func formatMoney(currency string, cents int) string {
	sign := ""
	if cents < 0 {
		sign = "-"
		cents = -cents
	}
	frac := cents % 100
	fracStr := strconv.Itoa(frac)
	if frac < 10 {
		fracStr = "0" + fracStr
	}
	return sign + currency + " " + strconv.Itoa(cents/100) + "." + fracStr
}

func formatSigned(currency string, cents int) string {
	if cents > 0 {
		return "+" + formatMoney(currency, cents)
	}
	return formatMoney(currency, cents)
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
