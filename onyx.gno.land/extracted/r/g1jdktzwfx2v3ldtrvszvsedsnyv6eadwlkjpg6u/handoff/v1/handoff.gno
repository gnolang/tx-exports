package handoff

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	recentItemLimit = 12
	historyPageSize = 12
)

type handoff struct {
	number  int
	from    address
	to      address
	outcome string
}

type item struct {
	name         string
	registeredBy address
	custodian    address
	pending      *handoff
	history      []handoff
}

var items = make(map[string]*item)
var recentItems []string

// Register records a new item and makes the signing account its first custodian.
func Register(cur realm, id string, name string) {
	caller := humanCaller(cur)
	if !validID(id) {
		panic("use 3 to 32 lowercase letters, digits or hyphens for the item ID")
	}
	if !validName(name) {
		panic("use 1 to 48 letters, digits, spaces or hyphens for the item name")
	}
	if items[id] != nil {
		panic("this item ID is already registered")
	}
	items[id] = &item{name: name, registeredBy: caller, custodian: caller}
	if len(recentItems) == recentItemLimit {
		recentItems = recentItems[1:]
	}
	recentItems = append(recentItems, id)
}

// Propose offers custody to a named receiving wallet.
func Propose(cur realm, id string, recipient address) {
	caller := humanCaller(cur)
	record := mustItem(id)
	if caller != record.custodian {
		panic("only the current custodian can propose a handoff")
	}
	if !recipient.IsValid() || recipient == caller {
		panic("choose a valid receiving wallet different from your own")
	}
	if record.pending != nil {
		panic("resolve the pending handoff first")
	}
	record.pending = &handoff{
		number: len(record.history) + 1,
		from:   caller,
		to:     recipient,
	}
}

// Accept completes the exact proposal signed by the intended recipient.
func Accept(cur realm, id string, proposal int) {
	caller := humanCaller(cur)
	record := mustItem(id)
	pending := mustProposal(record, proposal)
	if caller != pending.to {
		panic("only the named recipient can accept")
	}
	resolve(record, "Accepted")
	record.custodian = caller
}

// Decline records the recipient's refusal and leaves custody with the sender.
func Decline(cur realm, id string, proposal int) {
	caller := humanCaller(cur)
	record := mustItem(id)
	if caller != mustProposal(record, proposal).to {
		panic("only the named recipient can decline")
	}
	resolve(record, "Declined")
}

// Cancel lets the current custodian withdraw an unanswered proposal.
func Cancel(cur realm, id string, proposal int) {
	caller := humanCaller(cur)
	record := mustItem(id)
	if caller != mustProposal(record, proposal).from {
		panic("only the sender can cancel")
	}
	resolve(record, "Canceled")
}

// Custodian returns the recorded custodian. An unknown item returns an empty address.
func Custodian(id string) address {
	if record := items[id]; record != nil {
		return record.custodian
	}
	return address("")
}

func humanCaller(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("call Handoff directly from your wallet")
	}
	return caller.Address()
}

func mustItem(id string) *item {
	record := items[id]
	if record == nil {
		panic("item not found")
	}
	return record
}

func mustProposal(record *item, number int) *handoff {
	if record.pending == nil || record.pending.number != number {
		panic("this proposal is no longer pending")
	}
	return record.pending
}

func resolve(record *item, outcome string) {
	completed := *record.pending
	completed.outcome = outcome
	record.history = append(record.history, completed)
	record.pending = nil
}

func validID(s string) bool {
	if len(s) < 3 || len(s) > 32 || s[0] == '-' || s[len(s)-1] == '-' {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

func validName(s string) bool {
	if len(s) < 1 || len(s) > 48 || strings.TrimSpace(s) != s {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z') &&
			!(c >= '0' && c <= '9') && c != ' ' && c != '-' {
			return false
		}
	}
	return true
}

// Render serves a public item page and its record of completed proposals in gnoweb.
func Render(path string) string {
	base := "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome(base)
	}
	id, page := historyPath(path)
	record := items[id]
	if record == nil || page < 1 {
		return "# Item or history page not found\n\n[Back to Handoff](" + base + ")\n"
	}
	lastPage := (len(record.history) + historyPageSize - 1) / historyPageSize
	if page > 1 && page > lastPage {
		return "# Item or history page not found\n\n[Back to Handoff](" + base + ")\n"
	}
	return renderItem(base, id, record, page)
}

func historyPath(path string) (string, int) {
	parts := strings.Split(path, "/")
	if len(parts) == 1 {
		return parts[0], 1
	}
	if len(parts) != 2 || len(parts[1]) > 9 {
		return "", 0
	}
	page := 0
	for i := 0; i < len(parts[1]); i++ {
		c := parts[1][i]
		if c < '0' || c > '9' {
			return "", 0
		}
		page = page*10 + int(c-'0')
	}
	return parts[0], page
}

func renderHome(base string) string {
	var out strings.Builder
	out.WriteString("# Handoff\n\nRecord who accepted custody of shared equipment. Anyone can read an item page. A wallet is required to record a change.\n\n")
	out.WriteString("[Register an item](" + base + "$help&func=Register)\n\n")
	out.WriteString("## Recently registered equipment\n\n")
	if len(recentItems) == 0 {
		out.WriteString("No items have been registered yet.\n")
	}
	for i := len(recentItems) - 1; i >= 0; i-- {
		id := recentItems[i]
		out.WriteString("- [" + items[id].name + "](" + base + ":" + id + ") · `" + id + "`\n")
	}
	return out.String()
}

func renderItem(base string, id string, record *item, page int) string {
	var out strings.Builder
	out.WriteString("# " + record.name + "\n\nItem `" + id + "`\n\n**Current custodian**\n\n`" +
		record.custodian.String() + "`\n\n")
	out.WriteString("## Pending handoff\n\n")
	if p := record.pending; p != nil {
		number := strconv.Itoa(p.number)
		out.WriteString("Proposal " + number + " is waiting for `" + p.to.String() +
			"`. Custody stays with the current holder until acceptance.\n\n")
		args := "&arg1=" + id + "&arg2=" + number
		out.WriteString("[Accept](" + base + "$help&func=Accept" + args + ") · [Decline](" +
			base + "$help&func=Decline" + args + ") · [Cancel](" + base + "$help&func=Cancel" + args + ")\n\n")
	} else {
		out.WriteString("No pending handoff. [Propose a handoff](" + base + "$help&func=Propose&arg1=" + id + ")\n\n")
	}
	out.WriteString("## Custody history\n\n")
	start := len(record.history) - (page-1)*historyPageSize
	stop := start - historyPageSize
	if stop < 0 {
		stop = 0
	}
	for i := start - 1; i >= stop; i-- {
		h := record.history[i]
		out.WriteString("- **" + h.outcome + "** · proposal " + strconv.Itoa(h.number) +
			" · `" + h.from.String() + "` → `" + h.to.String() + "`\n")
	}
	if stop == 0 {
		out.WriteString("- **Registered** by `" + record.registeredBy.String() + "`\n")
	}
	if page > 1 {
		out.WriteString("\n[Newer records](" + base + ":" + id + "/" + strconv.Itoa(page-1) + ")\n")
	}
	if stop > 0 {
		out.WriteString("\n[Older records](" + base + ":" + id + "/" + strconv.Itoa(page+1) + ")\n")
	}
	out.WriteString("\nThis page records signed custody acknowledgments. The equipment changes hands in person.\n")
	return out.String()
}
