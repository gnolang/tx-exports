// Package tabkeeper implements a minimal group IOU and bill-splitting ledger.
// It records bills, member shares, self-reported payments, and payer
// confirmations without holding custody of funds or executing transfers.
//
// Gno v1.8.x stdlib notes:
//   - Pre-mainnet std.GetOrigCaller / std.GetBlockTime were removed from the
//     Gno stdlib.
//   - Caller identity in crossing functions comes from cur.Previous().Address()
//     on the cur realm parameter (preferred over chain/runtime/unsafe.OriginCaller()
//     per the Gno Security Guide, as it avoids tx.origin-style phishing while
//     preserving composability with other realms).
//   - Block timestamp comes from time.Now().Unix() in the "time" stdlib package.
package tabkeeper

import (
	"strconv"
	"strings"
	"time"
)

// Bill represents a single group expense recorded by its payer.
type Bill struct {
	ID        int
	Title     string
	Total     string
	Payer     address
	CreatedAt int64
	Settled   bool
}

// Share represents one member's owed portion of a bill.
type Share struct {
	Member     address
	Amount     string
	MarkedPaid bool
	Confirmed  bool
}

// Package-level realm state is unexported so external realms cannot mutate it directly.
var (
	bills  []*Bill
	shares = map[int][]*Share{}
)

// CreateBill records a new unsettled bill with the caller as payer and returns its ID.
// Note: cur realm is required for crossing functions in Gno v1.8.x; it is supplied
// automatically by the VM on gnokey maketx call and omitted from CLI -args.
func CreateBill(cur realm, title, total string) int {
	cleanTitle := strings.TrimSpace(title)
	if cleanTitle == "" {
		panic("tabkeeper: bill title cannot be empty")
	}
	cleanTotal := strings.TrimSpace(total)
	if cleanTotal == "" {
		panic("tabkeeper: bill total cannot be empty")
	}

	payer := cur.Previous().Address()
	if !payer.IsValid() {
		panic("tabkeeper: invalid payer address")
	}

	id := len(bills) + 1
	bills = append(bills, &Bill{
		ID:        id,
		Title:     cleanTitle,
		Total:     cleanTotal,
		Payer:     payer,
		CreatedAt: time.Now().Unix(),
		Settled:   false,
	})
	return id
}

// AddShare adds a member's owed share to an unsettled bill.
// Only the bill's payer may add shares, and each member may appear at most once per bill.
func AddShare(cur realm, billID int, member address, amount string) {
	bill := mustGetBill(billID)
	if cur.Previous().Address() != bill.Payer {
		panic("tabkeeper: only the payer can add shares")
	}
	if bill.Settled {
		panic("tabkeeper: cannot add share after settlement")
	}
	if !member.IsValid() {
		panic("tabkeeper: invalid member address")
	}

	cleanAmount := strings.TrimSpace(amount)
	if cleanAmount == "" {
		panic("tabkeeper: share amount cannot be empty")
	}
	if findShare(billID, member) != nil {
		panic("tabkeeper: duplicate share for member")
	}

	shares[billID] = append(shares[billID], &Share{
		Member:     member,
		Amount:     cleanAmount,
		MarkedPaid: false,
		Confirmed:  false,
	})
}

// MarkPaid allows the calling member to mark their own share as paid.
func MarkPaid(cur realm, billID int) {
	bill := mustGetBill(billID)
	if bill.Settled {
		panic("tabkeeper: cannot mark paid after settlement")
	}

	caller := cur.Previous().Address()
	share := findShare(billID, caller)
	if share == nil {
		panic("tabkeeper: caller has no share on this bill")
	}
	if share.Confirmed {
		panic("tabkeeper: share is already confirmed")
	}
	if share.MarkedPaid {
		panic("tabkeeper: share is already marked paid")
	}

	share.MarkedPaid = true
}

// ConfirmShare allows the bill's payer to confirm a member's payment after
// that member has called MarkPaid. When the last share is confirmed, the bill
// automatically transitions to settled.
func ConfirmShare(cur realm, billID int, member address) {
	bill := mustGetBill(billID)
	if cur.Previous().Address() != bill.Payer {
		panic("tabkeeper: only the payer can confirm shares")
	}
	if bill.Settled {
		panic("tabkeeper: cannot confirm share after settlement")
	}

	share := findShare(billID, member)
	if share == nil {
		panic("tabkeeper: member has no share on this bill")
	}
	if !share.MarkedPaid {
		panic("tabkeeper: cannot confirm share before member marks it paid")
	}
	if share.Confirmed {
		panic("tabkeeper: share is already confirmed")
	}

	share.Confirmed = true
	IsSettled(billID)
}

// IsSettled returns true if and only if the bill has at least one share and
// every share is confirmed. When true, it also ensures Bill.Settled is set.
//
// Declared non-crossing so callers can query it gas-free via vm/qeval (and
// other realms can read it directly). ConfirmShare calls IsSettled within its
// crossing frame so Bill.Settled is persisted on-chain as soon as the final
// share is confirmed.
func IsSettled(billID int) bool {
	bill := mustGetBill(billID)
	if bill.Settled {
		return true
	}

	billShares := shares[billID]
	if len(billShares) == 0 {
		return false
	}
	for _, s := range billShares {
		if !s.Confirmed {
			return false
		}
	}

	bill.Settled = true
	return true
}

// Render returns a Markdown view for gnoweb.
//   - "" or "/"          -> list of all bills
//   - "<id>" / "bill/<id>" -> detail view for a single bill
func Render(path string) string {
	trimmed := strings.Trim(strings.TrimSpace(path), "/")
	if trimmed == "" {
		return renderBillList()
	}

	idStr := strings.TrimPrefix(trimmed, "bill/")
	id, err := strconv.Atoi(idStr)
	if err != nil || id < 1 || id > len(bills) {
		return "# Bill Not Found\n\nNo bill matches path `" + escapeCell(path) + "`.\n"
	}
	return renderBillDetail(bills[id-1])
}

func renderBillList() string {
	var b strings.Builder
	b.WriteString("# Tabkeeper\n\n")

	if len(bills) == 0 {
		b.WriteString("No bills recorded yet.\n")
		return b.String()
	}

	b.WriteString("| ID | Title | Payer | Total | Status |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for _, bill := range bills {
		b.WriteString("| ")
		b.WriteString(strconv.Itoa(bill.ID))
		b.WriteString(" | ")
		b.WriteString(escapeCell(bill.Title))
		b.WriteString(" | `")
		b.WriteString(bill.Payer.String())
		b.WriteString("` | ")
		b.WriteString(escapeCell(bill.Total))
		b.WriteString(" | ")
		b.WriteString(billStatus(bill.Settled))
		b.WriteString(" |\n")
	}
	b.WriteString("\nView a bill's detail page by appending `:<id>` to this realm path (e.g. `:1`).\n")
	return b.String()
}

func renderBillDetail(bill *Bill) string {
	var b strings.Builder
	b.WriteString("# Bill #")
	b.WriteString(strconv.Itoa(bill.ID))
	b.WriteString(": ")
	b.WriteString(escapeCell(bill.Title))
	b.WriteString("\n\n")

	b.WriteString("- **Payer:** `")
	b.WriteString(bill.Payer.String())
	b.WriteString("`\n")
	b.WriteString("- **Total:** ")
	b.WriteString(escapeCell(bill.Total))
	b.WriteString("\n")
	b.WriteString("- **Created At (Unix):** ")
	b.WriteString(strconv.FormatInt(bill.CreatedAt, 10))
	b.WriteString("\n")
	b.WriteString("- **Status:** ")
	b.WriteString(billStatus(bill.Settled))
	b.WriteString("\n\n")

	billShares := shares[bill.ID]
	b.WriteString("## Shares\n\n")
	if len(billShares) == 0 {
		b.WriteString("No shares added yet.\n\n")
	} else {
		b.WriteString("| Member | Amount Owed | Marked Paid | Confirmed | State |\n")
		b.WriteString("| --- | --- | --- | --- | --- |\n")
		for _, s := range billShares {
			b.WriteString("| `")
			b.WriteString(s.Member.String())
			b.WriteString("` | ")
			b.WriteString(escapeCell(s.Amount))
			b.WriteString(" | ")
			b.WriteString(yesNo(s.MarkedPaid))
			b.WriteString(" | ")
			b.WriteString(yesNo(s.Confirmed))
			b.WriteString(" | ")
			b.WriteString(shareState(s))
			b.WriteString(" |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Who Still Owes\n\n")
	if len(billShares) == 0 {
		b.WriteString("No shares have been assigned yet.\n")
		return b.String()
	}

	var owed []*Share
	for _, s := range billShares {
		if !s.Confirmed {
			owed = append(owed, s)
		}
	}
	if len(owed) == 0 {
		b.WriteString("Nobody — all shares are confirmed and this bill is settled.\n")
		return b.String()
	}

	for _, s := range owed {
		b.WriteString("- `")
		b.WriteString(s.Member.String())
		b.WriteString("` — ")
		b.WriteString(escapeCell(s.Amount))
		if s.MarkedPaid {
			b.WriteString(" (marked paid, awaiting payer confirmation)\n")
		} else {
			b.WriteString(" (unpaid)\n")
		}
	}
	return b.String()
}

func mustGetBill(billID int) *Bill {
	if billID < 1 || billID > len(bills) {
		panic("tabkeeper: bill not found")
	}
	return bills[billID-1]
}

func findShare(billID int, member address) *Share {
	for _, s := range shares[billID] {
		if s.Member == member {
			return s
		}
	}
	return nil
}

func billStatus(settled bool) string {
	if settled {
		return "Settled"
	}
	return "Open"
}

func shareState(s *Share) string {
	if s.Confirmed {
		return "Confirmed"
	}
	if s.MarkedPaid {
		return "Pending Confirmation"
	}
	return "Owes"
}

func yesNo(v bool) string {
	if v {
		return "Yes"
	}
	return "No"
}

func escapeCell(s string) string {
	s = strings.ReplaceAll(s, "\r\n", " ")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	s = strings.ReplaceAll(s, "|", `\|`)
	return s
}
