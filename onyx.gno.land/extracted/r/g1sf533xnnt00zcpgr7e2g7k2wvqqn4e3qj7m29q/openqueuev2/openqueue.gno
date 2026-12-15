// Package openqueuev2 is OpenQueue: a public, transparent first-come
// first-served queue that lives entirely in a Gno realm.
//
// Anyone can join the queue with a display name, see their position,
// and cancel. The admin (initially the deployer) processes the next
// person in line and may remove a specific address (e.g. a no-show);
// every such action is an on-chain transaction, so it is publicly
// auditable and the order can never be quietly rearranged. This
// realm contains no logic to receive, hold, or send coins, and its
// mutating functions reject any coins sent with the call.
package openqueuev2

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	maxQueueSize = 500
	maxNameLen   = 40  // bytes (UTF-8), not runes
	maxNoteLen   = 140 // bytes (UTF-8), not runes
)

// Entry is one person waiting in the queue.
type Entry struct {
	Addr   address
	Name   string
	Note   string
	Ticket int
}

var (
	admin        address
	pendingAdmin address
	queue        []Entry
	nextTicket   int
	servedCount  int
	lastServed   string
)

func init(cur realm) {
	admin = cur.Previous().Address()
	nextTicket = 1
}

// caller is the immediate (previous-realm) caller, never the origin
// caller, so an intermediate realm cannot borrow the admin's rights.
func caller(cur realm) address {
	return cur.Previous().Address()
}

func requireAdmin(cur realm) {
	if caller(cur) != admin {
		panic("openqueue: only the admin can do that")
	}
}

// rejectCoins enforces the "no coins" promise: any coins attached to
// a call are refused instead of being silently accepted.
func rejectCoins() {
	if len(unsafe.OriginSend()) > 0 {
		panic("openqueue: this realm does not accept coins")
	}
}

func indexOf(addr address) int {
	for i, e := range queue {
		if e.Addr == addr {
			return i
		}
	}
	return -1
}

func removeAt(i int) Entry {
	e := queue[i]
	queue = append(queue[:i], queue[i+1:]...)
	return e
}

// validateText rejects table-breaking and invisible characters:
// '|' and newlines would forge table rows; control characters
// (incl. tab and NUL), DEL, line/paragraph separators, bidi
// controls and zero-width characters enable visual spoofing.
func validateText(s string) {
	for _, r := range s {
		if r == '|' || r < 0x20 || r == 0x7f ||
			r == 0x2028 || r == 0x2029 ||
			(r >= 0x202a && r <= 0x202e) ||
			(r >= 0x2066 && r <= 0x2069) ||
			r == 0x200b || r == 0x200c || r == 0x200d || r == 0xfeff {
			panic("openqueue: name and note must not contain '|' or control characters")
		}
	}
}

// escapeMarkdown neutralises Markdown/HTML metacharacters in user
// input before it is spliced into the Render table, so a name like
// "**admin**" or "[click](url)" renders as plain text.
func escapeMarkdown(s string) string {
	r := strings.NewReplacer(
		`\`, `\\`,
		"`", "\\`",
		"*", `\*`,
		"_", `\_`,
		"[", `\[`,
		"]", `\]`,
		"(", `\(`,
		")", `\)`,
		"<", "&lt;",
		">", "&gt;",
		"#", `\#`,
		"|", `\|`,
	)
	return r.Replace(s)
}

// Join adds the caller to the back of the queue and returns their
// 1-based position. One address may hold only one place in line
// (this is one place per address, not per person).
func Join(cur realm, name, note string) int {
	rejectCoins()
	name = strings.TrimSpace(name)
	note = strings.TrimSpace(note)
	if name == "" {
		panic("openqueue: name must not be empty")
	}
	if len(name) > maxNameLen {
		panic("openqueue: name too long (max 40 bytes)")
	}
	if len(note) > maxNoteLen {
		panic("openqueue: note too long (max 140 bytes)")
	}
	validateText(name)
	validateText(note)
	if len(queue) >= maxQueueSize {
		panic("openqueue: queue is full")
	}
	addr := caller(cur)
	if indexOf(addr) >= 0 {
		panic("openqueue: you are already in the queue")
	}
	queue = append(queue, Entry{Addr: addr, Name: name, Note: note, Ticket: nextTicket})
	nextTicket++
	return len(queue)
}

// Cancel removes the caller from the queue. It returns false if the
// caller was not in line. A cancelled address may join again later.
func Cancel(cur realm) bool {
	rejectCoins()
	i := indexOf(caller(cur))
	if i < 0 {
		return false
	}
	removeAt(i)
	return true
}

// ProcessNext serves the person at the front of the queue (admin
// only) and returns a human-readable summary of who was served.
func ProcessNext(cur realm) string {
	rejectCoins()
	requireAdmin(cur)
	if len(queue) == 0 {
		panic("openqueue: queue is empty")
	}
	e := removeAt(0)
	servedCount++
	lastServed = "#" + strconv.Itoa(e.Ticket) + " " + e.Name + " (" + string(e.Addr) + ")"
	return lastServed
}

// Remove drops a specific address from the queue (admin only), e.g.
// for no-shows or abuse. Returns false if the address was not in
// line. This is an explicit, on-chain admin power: the admin can
// remove any entry, but cannot insert or reorder entries.
func Remove(cur realm, addr string) bool {
	rejectCoins()
	requireAdmin(cur)
	i := indexOf(address(addr))
	if i < 0 {
		return false
	}
	removeAt(i)
	return true
}

// TransferAdmin starts a two-step admin handover (admin only): it
// only records the nominee. Admin rights move when the nominee
// calls AcceptAdmin, so a mistyped or unowned address can never
// permanently lock the queue — the current admin can simply
// nominate a different address instead.
func TransferAdmin(cur realm, newAdmin string) {
	rejectCoins()
	requireAdmin(cur)
	if !address(newAdmin).IsValid() {
		panic("openqueue: new admin must be a valid g1 address")
	}
	pendingAdmin = address(newAdmin)
}

// AcceptAdmin completes the handover: only the address nominated by
// TransferAdmin can call it, proving it controls the new admin key.
func AcceptAdmin(cur realm) {
	rejectCoins()
	if pendingAdmin == "" || caller(cur) != pendingAdmin {
		panic("openqueue: only the pending admin can accept")
	}
	admin = pendingAdmin
	pendingAdmin = ""
}

// PositionOf returns the 1-based position of an address, or 0 if it
// is not in the queue.
func PositionOf(addr string) int {
	return indexOf(address(addr)) + 1
}

// QueueLength returns how many people are waiting.
func QueueLength() int {
	return len(queue)
}

// ServedCount returns how many people have been processed.
func ServedCount() int {
	return servedCount
}

// Admin returns the current admin address.
func Admin() string {
	return string(admin)
}

// PendingAdmin returns the nominated next admin, or "" if none.
func PendingAdmin() string {
	return string(pendingAdmin)
}

// Render shows the live queue on gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# OpenQueue\n\n")
	b.WriteString("A public, transparent first-come first-served queue on Gno.land. ")
	b.WriteString("Join with `Join(name, note)`, leave with `Cancel()`. ")
	b.WriteString("The order below is on-chain and cannot be rearranged; ")
	b.WriteString("admin actions are on-chain transactions anyone can audit.\n\n")
	b.WriteString("- Waiting: " + strconv.Itoa(len(queue)) + "/" + strconv.Itoa(maxQueueSize) + "\n")
	b.WriteString("- Served: " + strconv.Itoa(servedCount) + "\n")
	if lastServed != "" {
		b.WriteString("- Last served: " + escapeMarkdown(lastServed) + "\n")
	}
	b.WriteString("- Admin: `" + string(admin) + "`\n\n")
	if len(queue) == 0 {
		b.WriteString("The queue is empty. Be the first to join.\n")
		return b.String()
	}
	b.WriteString("| Position | Ticket | Name | Note | Address |\n")
	b.WriteString("| --- | --- | --- | --- | --- |\n")
	for i, e := range queue {
		b.WriteString("| " + strconv.Itoa(i+1) +
			" | #" + strconv.Itoa(e.Ticket) +
			" | " + escapeMarkdown(e.Name) +
			" | " + escapeMarkdown(e.Note) +
			" | `" + string(e.Addr) + "` |\n")
	}
	return b.String()
}
