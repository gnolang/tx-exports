// Package splitbill is the SplitBill Tavern realm: a shared tavern table
// where a group runs up a tab together and settles it on-chain.
//
// Flow: someone creates a party (a table), friends join, anyone at the
// table can record an expense they fronted (and who shared it), and the
// realm continuously computes everyone's net balance. When the night is
// over, debtors pay their share into the realm and the realm distributes
// the pot to the creditors, so the whole table settles in the open.
//
// All amounts are in ugnot. The netting math lives in the pure package
// gno.land/p/g17tyclpp2dmgf4wgyu6h3e2kwgwhukugp5jdr0s/splitbillcalc.
package splitbill

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"sort"
	"strconv"
	"strings"

	"gno.land/p/g17tyclpp2dmgf4wgyu6h3e2kwgwhukugp5jdr0s/splitbillcalc"
)

// Expense is one recorded tab entry inside a party.
type Expense struct {
	Payer        address
	Amount       int64 // ugnot fronted by Payer
	Memo         string
	Participants []address // members sharing this expense
}

// Party is one tavern table.
type Party struct {
	ID        int
	Name      string
	Host      address
	Members   []address
	Expenses  []Expense
	PaidIn    map[address]int64 // ugnot each debtor has paid into the pot
	Settled   bool              // pot fully distributed to creditors
	Closed    bool              // no further joins/expenses
}

var parties []*Party

// ---------------------------------------------------------------------------
// Mutations
// ---------------------------------------------------------------------------

// CreateParty opens a new table. The caller becomes host and first member.
// Returns the party ID.
func CreateParty(cur realm, name string) int {
	caller := cur.Previous().Address()
	name = cleanText(name, 48)
	if name == "" {
		panic("party name must not be empty")
	}
	p := &Party{
		ID:      len(parties),
		Name:    name,
		Host:    caller,
		Members: []address{caller},
		PaidIn:  make(map[address]int64),
	}
	parties = append(parties, p)
	return p.ID
}

// JoinParty adds the caller to an open party.
func JoinParty(cur realm, id int) {
	caller := cur.Previous().Address()
	p := mustParty(id)
	if p.Closed {
		panic("party is closed")
	}
	if isMember(p, caller) {
		panic("already a member of this party")
	}
	p.Members = append(p.Members, caller)
}

// AddExpense records an expense fronted by the caller. participants is a
// comma-separated list of member addresses sharing the expense; pass ""
// to share it between all current members. The caller must be one of the
// participants or the host (you cannot charge people for a round the payer
// did not take part in unless you host the table).
func AddExpense(cur realm, id int, amount int64, memo string, participants string) {
	caller := cur.Previous().Address()
	p := mustParty(id)
	if p.Closed {
		panic("party is closed")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if !isMember(p, caller) {
		panic("only party members can add expenses")
	}
	parts := parseParticipants(p, participants)
	payerIn := false
	for _, a := range parts {
		if a == caller {
			payerIn = true
		}
	}
	if !payerIn && caller != p.Host {
		panic("payer must be among the participants")
	}
	p.Expenses = append(p.Expenses, Expense{
		Payer:        caller,
		Amount:       amount,
		Memo:         cleanText(memo, 80),
		Participants: parts,
	})
}

// PayShare lets a debtor pay exactly what they owe into the party pot.
// Attach the ugnot you owe as the transaction's send amount. Once every
// debtor has paid in, anyone can call Distribute to pay the creditors.
func PayShare(cur realm, id int) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()
	p := mustParty(id)
	if p.Closed {
		panic("party is closed")
	}
	if p.Settled {
		panic("party already settled")
	}
	balances := mustBalances(p)
	owed := -balances[caller]
	if owed <= 0 {
		panic("you owe nothing in this party")
	}
	already := p.PaidIn[caller]
	due := owed - already
	if due <= 0 {
		panic("you have already paid your share in full")
	}
	sent := unsafe.OriginSend()
	amt := sent.AmountOf("ugnot")
	if amt != due {
		panic("attach exactly " + strconv.FormatInt(due, 10) + " ugnot (your remaining share)")
	}
	p.PaidIn[caller] = already + amt
}

// Distribute pays every creditor their net balance out of the pot. It can
// only run once all debtors have paid in full.
func Distribute(cur realm, id int) {
	p := mustParty(id)
	if p.Settled {
		panic("party already settled")
	}
	balances := mustBalances(p)
	totalDebt := splitbillcalc.TotalDebt(balances)
	if totalDebt == 0 {
		panic("nothing to settle")
	}
	var paid int64
	for _, v := range p.PaidIn {
		paid += v
	}
	if paid < totalDebt {
		panic("not all debtors have paid their share yet")
	}
	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	// Pay each creditor their full net balance straight out of the pot.
	creditors := sortedAddresses(balances, true)
	for _, c := range creditors {
		amt := balances[c]
		banker_.SendCoins(realmAddr, c, chain.NewCoins(chain.NewCoin("ugnot", amt)))
	}
	p.Settled = true
}

// CloseParty closes a party to new joins and expenses. Only the host can
// close, and only once the table is square: either nothing is owed, or the
// pot has been distributed.
func CloseParty(cur realm, id int) {
	caller := cur.Previous().Address()
	p := mustParty(id)
	if caller != p.Host {
		panic("only the host can close the party")
	}
	if p.Closed {
		panic("party already closed")
	}
	if !p.Settled && len(p.Expenses) > 0 {
		balances := mustBalances(p)
		if splitbillcalc.TotalDebt(balances) > 0 {
			panic("party has unsettled balances")
		}
	}
	p.Closed = true
}

// ---------------------------------------------------------------------------
// Views
// ---------------------------------------------------------------------------

// GetParty returns a one-line summary of a party.
func GetParty(id int) string {
	p := mustParty(id)
	return "party " + itoa(p.ID) + " " + strconv.Quote(p.Name) +
		" host=" + p.Host.String() +
		" members=" + itoa(len(p.Members)) +
		" expenses=" + itoa(len(p.Expenses)) +
		" settled=" + boolStr(p.Settled) +
		" closed=" + boolStr(p.Closed)
}

// GetBalances returns the net balance of every member (ugnot): positive
// means the table owes them, negative means they owe the table.
func GetBalances(id int) string {
	p := mustParty(id)
	balances := mustBalances(p)
	var sb strings.Builder
	for _, a := range sortedAddresses(balances, false) {
		sb.WriteString(a.String() + " " + i64toa(balances[a]) + "\n")
	}
	return sb.String()
}

// GetSettlement returns the minimal transfer list that settles the party.
func GetSettlement(id int) string {
	p := mustParty(id)
	balances := mustBalances(p)
	var sb strings.Builder
	for _, tr := range splitbillcalc.SettleTransfers(balances) {
		sb.WriteString(tr.From.String() + " -> " + tr.To.String() + " : " + i64toa(tr.Amount) + " ugnot\n")
	}
	return sb.String()
}

// PartyCount returns how many parties exist.
func PartyCount() int {
	return len(parties)
}

// ---------------------------------------------------------------------------
// Render (the public split board)
// ---------------------------------------------------------------------------

func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	trimmed := strings.TrimPrefix(path, "party/")
	id, err := strconv.Atoi(trimmed)
	if err != nil || id < 0 || id >= len(parties) {
		return "# SplitBill Tavern\n\nUnknown party. [Back to all tables](./)"
	}
	return renderParty(parties[id])
}

func renderIndex() string {
	var sb strings.Builder
	sb.WriteString("# SplitBill Tavern\n\n")
	sb.WriteString("Split the tab, settle on-chain. One table, one pot, no IOUs left behind.\n\n")
	if len(parties) == 0 {
		sb.WriteString("No tables yet. Create the first one with `CreateParty`.\n")
		return sb.String()
	}
	sb.WriteString("## Open tables\n\n")
	for _, p := range parties {
		sb.WriteString("- [" + p.Name + "](party/" + itoa(p.ID) + ") — " +
			itoa(len(p.Members)) + " members, " + itoa(len(p.Expenses)) + " expenses")
		if p.Settled {
			sb.WriteString(" — settled")
		}
		if p.Closed {
			sb.WriteString(" — closed")
		}
		sb.WriteString("\n")
	}
	return sb.String()
}

func renderParty(p *Party) string {
	var sb strings.Builder
	sb.WriteString("# " + p.Name + " (table " + itoa(p.ID) + ")\n\n")
	sb.WriteString("Host: " + p.Host.String() + "\n\n")
	sb.WriteString("## Members\n\n")
	for _, m := range p.Members {
		sb.WriteString("- " + m.String() + "\n")
	}
	sb.WriteString("\n## Tab\n\n")
	if len(p.Expenses) == 0 {
		sb.WriteString("Nothing on the tab yet.\n")
	} else {
		sb.WriteString("| # | Paid by | Amount (ugnot) | Memo | Shared by |\n")
		sb.WriteString("|---|---------|---------------|------|-----------|\n")
		for i, e := range p.Expenses {
			sb.WriteString("| " + itoa(i+1) + " | " + e.Payer.String() + " | " +
				i64toa(e.Amount) + " | " + e.Memo + " | " +
				itoa(len(e.Participants)) + " members |\n")
		}
	}
	balances := mustBalances(p)
	sb.WriteString("\n## Balances (ugnot)\n\n")
	sb.WriteString("| Member | Net |\n|--------|-----|\n")
	for _, a := range sortedAddresses(balances, false) {
		sb.WriteString("| " + a.String() + " | " + i64toa(balances[a]) + " |\n")
	}
	trs := splitbillcalc.SettleTransfers(balances)
	if len(trs) > 0 {
		sb.WriteString("\n## To settle up\n\n")
		for _, tr := range trs {
			sb.WriteString("- " + tr.From.String() + " pays " + tr.To.String() + " : " + i64toa(tr.Amount) + " ugnot\n")
		}
	}
	if p.Settled {
		sb.WriteString("\nSettled on-chain: the pot has been distributed.\n")
	}
	if p.Closed {
		sb.WriteString("\nThis table is closed.\n")
	}
	sb.WriteString("\n[All tables](./)\n")
	return sb.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

func mustParty(id int) *Party {
	if id < 0 || id >= len(parties) {
		panic("party not found")
	}
	return parties[id]
}

func mustBalances(p *Party) map[address]int64 {
	expenses := make([]splitbillcalc.Expense, len(p.Expenses))
	for i, e := range p.Expenses {
		expenses[i] = splitbillcalc.Expense{
			Payer:        e.Payer,
			Amount:       e.Amount,
			Participants: e.Participants,
		}
	}
	balances, err := splitbillcalc.NetBalances(expenses)
	if err != nil {
		panic(err)
	}
	// Every member appears on the board, even with a zero balance.
	for _, m := range p.Members {
		if _, ok := balances[m]; !ok {
			balances[m] = 0
		}
	}
	return balances
}

func isMember(p *Party, a address) bool {
	for _, m := range p.Members {
		if m == a {
			return true
		}
	}
	return false
}

// parseParticipants parses a comma-separated address list, or returns all
// members when the input is empty. Every listed address must be a member.
func parseParticipants(p *Party, s string) []address {
	s = strings.TrimSpace(s)
	if s == "" {
		out := make([]address, len(p.Members))
		copy(out, p.Members)
		return out
	}
	raw := strings.Split(s, ",")
	out := make([]address, 0, len(raw))
	for _, r := range raw {
		a := address(strings.TrimSpace(r))
		if !isMember(p, a) {
			panic("participant is not a party member: " + string(a))
		}
		out = append(out, a)
	}
	return out
}

// addressList sorts addresses ascending. It implements sort.Interface.
type addressList []address

func (l addressList) Len() int           { return len(l) }
func (l addressList) Less(i, j int) bool { return l[i] < l[j] }
func (l addressList) Swap(i, j int)      { l[i], l[j] = l[j], l[i] }

// sortedAddresses returns the keys of balances sorted by address; when
// positiveOnly is set, only addresses with a positive balance are returned.
func sortedAddresses(balances map[address]int64, positiveOnly bool) []address {
	out := make(addressList, 0, len(balances))
	for a, b := range balances {
		if positiveOnly && b <= 0 {
			continue
		}
		out = append(out, a)
	}
	sort.Sort(out)
	return []address(out)
}

func itoa(i int) string     { return strconv.Itoa(i) }
func i64toa(i int64) string { return strconv.FormatInt(i, 10) }

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

// cleanText trims user text for safe markdown rendering: it strips the
// characters that could break the board layout or inject markdown
// structure, and caps the length.
func cleanText(s string, maxLen int) string {
	replacer := strings.NewReplacer(
		"|", "/",
		"[", "(",
		"]", ")",
		"<", "",
		">", "",
		"`", "'",
		"\n", " ",
		"\r", " ",
		"#", "",
	)
	s = strings.TrimSpace(replacer.Replace(s))
	if len(s) > maxLen {
		s = s[:maxLen]
	}
	return s
}
