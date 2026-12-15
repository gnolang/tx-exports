// Package helpboard is a neighborhood mutual-aid board.
//
// Anyone can post a small request — carry groceries upstairs, fix a phone
// setting, water the plants — with a category and a rough area label like
// "Riverside, Block C". A neighbor claims it, does the thing, and the
// requester confirms it is done. Confirming increments the helper's public
// reputation count, so the board slowly answers "who actually shows up
// around here?" without money, ratings, or personal data.
//
// Privacy is a design rule, not a setting: there is no field for a phone
// number, exact address, or real name, long digit runs (phone-number shaped)
// are rejected, and the area is a coarse label only. Neighbors arrange the
// details off-board, in person or however they already talk.
package helpboard

import (
	"strconv"
	"strings"

	"chain"
)

const (
	maxTitleLen       = 60
	maxDescriptionLen = 160
	maxAreaLen        = 32

	// Anti-spam caps: enough for a real neighbor, too few for a flood.
	maxActivePerRequester = 3 // open + claimed requests per address
	maxClaimedPerHelper   = 3 // requests one helper can hold at once

	maxRecentDone  = 5
	maxLeaderboard = 10
)

// categories is the fixed set a request can belong to, in display order.
// A fixed set keeps the board scannable and stops free-text tag spam.
var categories = []string{
	"errands",
	"groceries",
	"tech",
	"moving",
	"repairs",
	"tutoring",
	"companionship",
	"other",
}

type requestStatus int

const (
	statusOpen requestStatus = iota
	statusClaimed
	statusDone
	statusCancelled
)

func (s requestStatus) String() string {
	switch s {
	case statusOpen:
		return "open"
	case statusClaimed:
		return "claimed"
	case statusDone:
		return "done"
	case statusCancelled:
		return "cancelled"
	}
	return "unknown"
}

type request struct {
	id          int
	requester   address
	claimer     address // zero address until claimed
	title       string
	category    string
	description string
	area        string
	status      requestStatus
}

var (
	requests []*request
	helped   = map[address]int{} // helper -> confirmed helps
	thanks   = map[address]int{} // requester -> helps received & confirmed
)

// PostRequest puts a new request on the board and returns its ID.
// category must be one of: errands, groceries, tech, moving, repairs,
// tutoring, companionship, other. area is a coarse label only — never a
// street address or phone number.
func PostRequest(cur realm, title, category, description, area string) int {
	requester := caller(cur)
	title = clean(title, maxTitleLen, "title")
	description = clean(description, maxDescriptionLen, "description")
	area = clean(area, maxAreaLen, "area label")
	category = cleanCategory(category)
	if activeRequestsOf(requester) >= maxActivePerRequester {
		panic("you already have 3 active requests; finish or cancel one first")
	}
	r := &request{
		id:          len(requests) + 1,
		requester:   requester,
		title:       title,
		category:    category,
		description: description,
		area:        area,
		status:      statusOpen,
	}
	requests = append(requests, r)
	chain.Emit("RequestPosted",
		"request", strconv.Itoa(r.id),
		"category", r.category,
		"area", r.area)
	return r.id
}

// Claim takes an open request. One claimer at a time, and you cannot
// claim your own request — reputation has to come from a neighbor.
func Claim(cur realm, requestID int) {
	helper := caller(cur)
	r := mustRequest(requestID)
	if r.status != statusOpen {
		panic("request is not open")
	}
	if r.requester == helper {
		panic("you cannot claim your own request")
	}
	if claimedBy(helper) >= maxClaimedPerHelper {
		panic("you are already helping with 3 requests; finish or release one first")
	}
	r.claimer = helper
	r.status = statusClaimed
	chain.Emit("RequestClaimed", "request", strconv.Itoa(r.id))
}

// Release puts a claimed request back on the open board. Only the
// claimer can release; life happens, and the request should not get stuck.
func Release(cur realm, requestID int) {
	helper := caller(cur)
	r := mustRequest(requestID)
	if r.status != statusClaimed {
		panic("request is not claimed")
	}
	if r.claimer != helper {
		panic("only the claimer can release this request")
	}
	r.claimer = address("")
	r.status = statusOpen
	chain.Emit("RequestReleased", "request", strconv.Itoa(r.id))
}

// ConfirmDone is the requester's "yes, they helped". It closes the
// request, adds one to the helper's reputation, and one to the
// requester's thanks count.
func ConfirmDone(cur realm, requestID int) {
	requester := caller(cur)
	r := mustRequest(requestID)
	if r.requester != requester {
		panic("only the requester can confirm this request")
	}
	if r.status != statusClaimed {
		panic("request is not claimed")
	}
	r.status = statusDone
	helped[r.claimer]++
	thanks[r.requester]++
	chain.Emit("RequestDone",
		"request", strconv.Itoa(r.id),
		"helperHelped", strconv.Itoa(helped[r.claimer]))
}

// Cancel withdraws an open request. A claimed request cannot be
// cancelled out from under a helper; ask them to release it first.
func Cancel(cur realm, requestID int) {
	requester := caller(cur)
	r := mustRequest(requestID)
	if r.requester != requester {
		panic("only the requester can cancel this request")
	}
	if r.status != statusOpen {
		panic("only an open request can be cancelled")
	}
	r.status = statusCancelled
	chain.Emit("RequestCancelled", "request", strconv.Itoa(r.id))
}

// RequestCount returns how many requests have ever been posted.
func RequestCount() int {
	return len(requests)
}

// OpenCount returns how many requests are waiting for a helper.
func OpenCount() int {
	n := 0
	for _, r := range requests {
		if r.status == statusOpen {
			n++
		}
	}
	return n
}

// HelpedCount returns an address's reputation: confirmed helps given.
func HelpedCount(helper address) int {
	return helped[helper]
}

// ThanksCount returns how many confirmed helps an address has received.
func ThanksCount(requester address) int {
	return thanks[requester]
}

// StatusOf returns "open", "claimed", "done", or "cancelled".
func StatusOf(requestID int) string {
	return mustRequest(requestID).status.String()
}

// Render shows the public board: open requests grouped by category,
// work in progress, recent confirmed helps, and the helper leaderboard.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# HelpBoard\n\n")
	b.WriteString("A neighborhood mutual-aid board. Post a small request, a neighbor claims it, ")
	b.WriteString("you confirm when it is done, and their helper reputation grows. ")
	b.WriteString("Area labels only — no phone numbers, no exact addresses, no real names needed.\n\n")
	b.WriteString("**" + strconv.Itoa(OpenCount()) + " open** · " +
		strconv.Itoa(countStatus(statusClaimed)) + " in progress · " +
		strconv.Itoa(countStatus(statusDone)) + " done · " +
		strconv.Itoa(RequestCount()) + " posted in total\n\n")

	b.WriteString("## Open requests\n\n")
	if OpenCount() == 0 {
		b.WriteString("Nothing waiting right now. Post the first request with `PostRequest`.\n\n")
	}
	for _, category := range categories {
		var lines []string
		for _, r := range requests {
			if r.status == statusOpen && r.category == category {
				lines = append(lines, requestLine(r))
			}
		}
		if len(lines) == 0 {
			continue
		}
		b.WriteString("### " + categoryLabel(category) + "\n\n")
		for _, line := range lines {
			b.WriteString(line)
		}
		b.WriteString("\n")
	}

	b.WriteString("## In progress\n\n")
	claimed := 0
	for _, r := range requests {
		if r.status != statusClaimed {
			continue
		}
		claimed++
		b.WriteString(requestLine(r))
		b.WriteString("  Helper: `" + shortAddr(r.claimer) + "` (" +
			strconv.Itoa(helped[r.claimer]) + " helps so far)\n")
	}
	if claimed == 0 {
		b.WriteString("Nobody is mid-help right now.\n")
	}
	b.WriteString("\n")

	b.WriteString("## Recently done\n\n")
	done := 0
	for i := len(requests) - 1; i >= 0 && done < maxRecentDone; i-- {
		r := requests[i]
		if r.status != statusDone {
			continue
		}
		done++
		b.WriteString("- ✅ #" + strconv.Itoa(r.id) + " " + escape(r.title) +
			" (" + categoryLabel(r.category) + ", " + escape(r.area) + ") — helped by `" +
			shortAddr(r.claimer) + "`\n")
	}
	if done == 0 {
		b.WriteString("No confirmed helps yet. Be the first good neighbor.\n")
	}
	b.WriteString("\n")

	b.WriteString("## Top helpers\n\n")
	leaders := leaderboard()
	if len(leaders) == 0 {
		b.WriteString("No helpers on the board yet.\n")
	}
	for i, entry := range leaders {
		b.WriteString(strconv.Itoa(i+1) + ". `" + shortAddr(entry.addr) + "` — " +
			strconv.Itoa(entry.count) + " confirmed helps\n")
	}
	return b.String()
}

type leaderEntry struct {
	addr  address
	count int
}

// leaderboard returns helpers sorted by confirmed helps, highest first.
// Ties break by address string so the order is deterministic.
func leaderboard() []leaderEntry {
	var entries []leaderEntry
	for addr, count := range helped {
		if count > 0 {
			entries = append(entries, leaderEntry{addr: addr, count: count})
		}
	}
	for i := 0; i < len(entries); i++ {
		for j := i + 1; j < len(entries); j++ {
			a, b := entries[i], entries[j]
			if b.count > a.count || (b.count == a.count && b.addr.String() < a.addr.String()) {
				entries[i], entries[j] = b, a
			}
		}
	}
	if len(entries) > maxLeaderboard {
		entries = entries[:maxLeaderboard]
	}
	return entries
}

func requestLine(r *request) string {
	return "- **#" + strconv.Itoa(r.id) + " " + escape(r.title) + "** (" +
		categoryLabel(r.category) + " · " + escape(r.area) + ") — " +
		escape(r.description) + "\n"
}

func categoryLabel(category string) string {
	if category == "" {
		return category
	}
	return strings.ToUpper(category[:1]) + category[1:]
}

func cleanCategory(category string) string {
	category = strings.ToLower(strings.TrimSpace(category))
	for _, allowed := range categories {
		if category == allowed {
			return category
		}
	}
	panic("category must be one of: " + strings.Join(categories, ", "))
}

func countStatus(status requestStatus) int {
	n := 0
	for _, r := range requests {
		if r.status == status {
			n++
		}
	}
	return n
}

func activeRequestsOf(requester address) int {
	n := 0
	for _, r := range requests {
		if r.requester == requester && (r.status == statusOpen || r.status == statusClaimed) {
			n++
		}
	}
	return n
}

func claimedBy(helper address) int {
	n := 0
	for _, r := range requests {
		if r.claimer == helper && r.status == statusClaimed {
			n++
		}
	}
	return n
}

func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	return cur.Previous().Address()
}

func mustRequest(requestID int) *request {
	if requestID < 1 || requestID > len(requests) {
		panic("request not found")
	}
	return requests[requestID-1]
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func clean(value string, maxLen int, label string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		panic(label + " is required")
	}
	if len(value) > maxLen {
		panic(label + " is too long")
	}
	if strings.ContainsAny(value, "\n\r") {
		panic(label + " must be one line")
	}
	if hasLongDigitRun(value) {
		panic(label + " looks like it contains a phone number; keep contact details off the board")
	}
	return value
}

// hasLongDigitRun reports whether the text contains 7+ digits in a row,
// which is phone-number shaped. Short numbers ("2 bags", "3rd floor")
// stay fine.
func hasLongDigitRun(value string) bool {
	run := 0
	for i := 0; i < len(value); i++ {
		if value[i] >= '0' && value[i] <= '9' {
			run++
			if run >= 7 {
				return true
			}
		} else {
			run = 0
		}
	}
	return false
}

func escape(value string) string {
	r := strings.NewReplacer("\\", "\\\\", "|", "\\|", "<", "&lt;", ">", "&gt;", "#", "\\#", "*", "\\*", "_", "\\_", "`", "\\`")
	return r.Replace(value)
}
