// Package openqueue is OpenQueue: a public, transparent first-come
// first-served queue that lives entirely in a Gno realm.
//
// Anyone can join the queue with a display name, see their position,
// and cancel. The admin (initially the deployer) processes the next
// person in line. Every state change is an on-chain transaction, so
// the order can never be quietly rearranged. No coins are held,
// moved, or accepted by this realm.
package openqueue

import (
	"strconv"
	"strings"
)

const (
	maxQueueSize = 500
	maxNameLen   = 40
	maxNoteLen   = 140
)

// Entry is one person waiting in the queue.
type Entry struct {
	Addr   address
	Name   string
	Note   string
	Ticket int
}

var (
	admin       address
	queue       []Entry
	nextTicket  int
	servedCount int
	lastServed  string
)

func init(cur realm) {
	admin = cur.Previous().Address()
	nextTicket = 1
}

func caller(cur realm) address {
	return cur.Previous().Address()
}

func requireAdmin(cur realm) {
	if caller(cur) != admin {
		panic("openqueue: only the admin can do that")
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

// Join adds the caller to the back of the queue and returns their
// 1-based position. One address may hold only one place in line.
func Join(cur realm, name, note string) int {
	name = strings.TrimSpace(name)
	note = strings.TrimSpace(note)
	if name == "" {
		panic("openqueue: name must not be empty")
	}
	if len(name) > maxNameLen {
		panic("openqueue: name too long (max 40 chars)")
	}
	if len(note) > maxNoteLen {
		panic("openqueue: note too long (max 140 chars)")
	}
	if strings.ContainsAny(name+note, "|\n\r") {
		panic("openqueue: name and note must not contain '|' or newlines")
	}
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
// caller was not in line.
func Cancel(cur realm) bool {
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
// for no-shows or abuse. Returns false if the address was not in line.
func Remove(cur realm, addr string) bool {
	requireAdmin(cur)
	i := indexOf(address(addr))
	if i < 0 {
		return false
	}
	removeAt(i)
	return true
}

// TransferAdmin hands admin rights to a new address (admin only).
func TransferAdmin(cur realm, newAdmin string) {
	requireAdmin(cur)
	if len(newAdmin) != 41 || !strings.HasPrefix(newAdmin, "g1") {
		panic("openqueue: new admin must be a g1 address")
	}
	admin = address(newAdmin)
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

// Render shows the live queue on gnoweb.
func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# OpenQueue\n\n")
	b.WriteString("A public, transparent first-come first-served queue on Gno.land. ")
	b.WriteString("Join with `Join(name, note)`, leave with `Cancel()`. ")
	b.WriteString("The order below is on-chain and cannot be rearranged.\n\n")
	b.WriteString("- Waiting: " + strconv.Itoa(len(queue)) + "\n")
	b.WriteString("- Served: " + strconv.Itoa(servedCount) + "\n")
	if lastServed != "" {
		b.WriteString("- Last served: " + lastServed + "\n")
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
			" | " + e.Name +
			" | " + e.Note +
			" | `" + string(e.Addr) + "` |\n")
	}
	return b.String()
}
