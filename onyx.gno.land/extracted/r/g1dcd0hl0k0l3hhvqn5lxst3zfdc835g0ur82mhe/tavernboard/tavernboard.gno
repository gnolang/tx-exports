// Package tavernboard implements TavernBoard, a simple on-chain tavern
// board as a Gno realm.
//
// On-chain path:
//
//	gno.land/r/g1dcd0hl0k0l3hhvqn5lxst3zfdc835g0ur82mhe/tavernboard
//
// Features:
//   - Daily check-in, once per address per UTC day. The realm stores the
//     last visit day and the total number of visits per user.
//   - A short message board. Only the latest maxMessages messages are
//     kept; older messages are dropped.
//   - Render(path), the gnoweb page: totals plus the latest messages.
//
// API (exported, called via `gnokey maketx call` once deployed):
//
//	CheckIn() string             -- check the caller in for today
//	PostMessage(text) string     -- post a short message to the board
//	TotalCheckIns() int          -- total check-ins across all users
//	VisitCount(addr) int         -- total visits of one address
//	LastVisitDay(addr) int64     -- UTC day number of the last visit (0 = never)
//	MessageCount() int           -- number of messages currently stored
//	Render(path) string          -- gnoweb page
package tavernboard

import (
	"strconv"
	"strings"
	"time"
)

// maxMessages is the number of board messages kept in state.
const maxMessages = 20

// maxMessageLen is the maximum length of one board message, in bytes.
const maxMessageLen = 280

// Message is one entry on the board.
type Message struct {
	Author address
	Text   string
	Day    int64 // UTC day number, see today()
}

var (
	totalCheckIns int
	lastVisitDay  map[address]int64
	visitCount    map[address]int
	messages      []Message
)

func init() {
	lastVisitDay = make(map[address]int64)
	visitCount = make(map[address]int)
}

// today returns the current UTC day number (days since the Unix epoch).
// In `gno test`, time.Now() is fixed by the test machine, which makes the
// daily check-in logic deterministic in tests.
func today() int64 {
	return time.Now().UTC().Unix() / 86400
}

// checkIn records a visit of addr on day. A second check-in on the same
// day is a no-op and reports that fact instead of counting twice.
func checkIn(addr address, day int64) string {
	if last, ok := lastVisitDay[addr]; ok && last == day {
		return "already checked in today"
	}
	lastVisitDay[addr] = day
	visitCount[addr]++
	totalCheckIns++
	return "checked in, visit #" + strconv.Itoa(visitCount[addr])
}

// CheckIn checks the caller in for today.
func CheckIn(cur realm) string {
	caller := cur.Previous().Address()
	return checkIn(caller, today())
}

// postMessage appends a message by addr, keeping only the latest
// maxMessages messages. Empty or over-long messages are rejected.
func postMessage(addr address, text string, day int64) string {
	text = strings.TrimSpace(text)
	if text == "" {
		return "error: empty message"
	}
	if len(text) > maxMessageLen {
		return "error: message too long"
	}
	messages = append(messages, Message{Author: addr, Text: text, Day: day})
	if len(messages) > maxMessages {
		messages = messages[len(messages)-maxMessages:]
	}
	return "posted, board now holds " + strconv.Itoa(len(messages)) + " messages"
}

// PostMessage posts a short message from the caller to the board.
func PostMessage(cur realm, text string) string {
	caller := cur.Previous().Address()
	return postMessage(caller, text, today())
}

// TotalCheckIns returns the total number of check-ins across all users.
func TotalCheckIns() int {
	return totalCheckIns
}

// VisitCount returns the total number of visits of one address.
func VisitCount(addr address) int {
	return visitCount[addr]
}

// LastVisitDay returns the UTC day number of the last visit of addr,
// or 0 if the address never checked in.
func LastVisitDay(addr address) int64 {
	return lastVisitDay[addr]
}

// MessageCount returns the number of messages currently stored.
func MessageCount() int {
	return len(messages)
}

// Render is the gnoweb page for the realm. It shows the totals and the
// latest messages, newest first.
func Render(path string) string {
	out := "# TavernBoard\n\n"
	out += "An on-chain tavern board. Check in once a day, leave a short note.\n\n"
	out += "Total check-ins: " + strconv.Itoa(totalCheckIns) + "\n\n"
	out += "Messages on the board: " + strconv.Itoa(len(messages)) + "\n\n"
	out += "## Latest messages\n\n"
	if len(messages) == 0 {
		out += "No messages yet. Be the first to leave one.\n"
		return out
	}
	for i := len(messages) - 1; i >= 0; i-- {
		m := messages[i]
		out += "- " + m.Author.String() + " (day " + strconv.FormatInt(m.Day, 10) + "): " + m.Text + "\n"
	}
	return out
}
