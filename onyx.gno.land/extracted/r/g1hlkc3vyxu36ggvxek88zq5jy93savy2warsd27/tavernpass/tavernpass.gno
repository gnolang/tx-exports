// Package tavernpass is an on-chain event check-in and attendance-badge
// ledger for Gno.land. Organizers create events with a capacity; attendees
// claim exactly one badge per event from their own wallet; the realm renders
// a public gallery of events and badge holders on gnoweb.
//
// Built for the Gnome Tavern hackathon (DoraHacks), target testnet Onyx.
package tavernpass

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
)

type Event struct {
	ID        int64
	Title     string
	Organizer address
	Capacity  int64
	Claimed   int64
	Open      bool
	ClaimHash string // hex sha256 of the secret claim code; "" = open claim
	Holders   []address
}

var (
	events   []*Event
	badges   = map[string]bool{} // "eventID:address" -> claimed
	byHolder = map[address]int64{}
)

// caller returns the signing wallet, refusing relayed calls so nobody can
// claim a badge on someone else's behalf.
func caller(cur realm) address {
	if !cur.Previous().IsUserCall() {
		panic("tavernpass: direct wallet call required")
	}
	return cur.Previous().Address()
}

// CreateEvent registers a new event and returns its id. claimCodeHash is
// the hex sha256 of a secret code shared only with physical attendees;
// pass "" for an open event anyone may claim.
func CreateEvent(cur realm, title string, capacity int64, claimCodeHash string) int64 {
	org := caller(cur)
	title = strings.TrimSpace(title)
	if title == "" || len(title) > 80 {
		panic("tavernpass: title must be 1-80 chars")
	}
	if capacity < 1 || capacity > 10000 {
		panic("tavernpass: capacity must be 1-10000")
	}
	ev := &Event{
		ID:        int64(len(events)) + 1,
		Title:     title,
		Organizer: org,
		Capacity:  capacity,
		Open:      true,
		ClaimHash: strings.ToLower(strings.TrimSpace(claimCodeHash)),
	}
	events = append(events, ev)
	return ev.ID
}

// ClaimBadge mints the caller's single attendance badge for an event.
// For code-gated events, code must match the organizer's secret.
func ClaimBadge(cur realm, eventID int64, code string) {
	who := caller(cur)
	ev := mustEvent(eventID)
	if !ev.Open {
		panic("tavernpass: event is closed")
	}
	key := strconv.FormatInt(eventID, 10) + ":" + string(who)
	if badges[key] {
		panic("tavernpass: badge already claimed")
	}
	if ev.ClaimHash != "" {
		sum := sha256.Sum256([]byte(code))
		if hex.EncodeToString(sum[:]) != ev.ClaimHash {
			panic("tavernpass: wrong claim code")
		}
	}
	if ev.Claimed >= ev.Capacity {
		panic("tavernpass: event is full")
	}
	badges[key] = true
	ev.Holders = append(ev.Holders, who)
	ev.Claimed++
	byHolder[who]++
}

// CloseEvent stops further claims; only the organizer may close.
func CloseEvent(cur realm, eventID int64) {
	who := caller(cur)
	ev := mustEvent(eventID)
	if ev.Organizer != who {
		panic("tavernpass: only the organizer can close")
	}
	ev.Open = false
}

// HasBadge reports whether an address holds a badge for an event.
func HasBadge(eventID int64, who address) bool {
	return badges[strconv.FormatInt(eventID, 10)+":"+string(who)]
}

// Holders returns the badge holder addresses of an event, comma-joined.
func Holders(eventID int64) string {
	ev := mustEvent(eventID)
	parts := make([]string, len(ev.Holders))
	for i, h := range ev.Holders {
		parts[i] = string(h)
	}
	return strings.Join(parts, ",")
}

// BadgeCount returns how many badges an address holds across all events.
func BadgeCount(who address) int64 { return byHolder[who] }

func mustEvent(id int64) *Event {
	if id < 1 || id > int64(len(events)) {
		panic("tavernpass: no such event")
	}
	return events[id-1]
}

// Render serves the gnoweb gallery: "" lists events, "e/<id>" shows one.
func Render(path string) string {
	if strings.HasPrefix(path, "e/") {
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "e/"), 10, 64)
		if err != nil || id < 1 || id > int64(len(events)) {
			return "# TavernPass\n\nNo such event.\n"
		}
		ev := events[id-1]
		var b strings.Builder
		b.WriteString("# 🎟️ " + ev.Title + "\n\n")
		b.WriteString("- Organizer: `" + string(ev.Organizer) + "`\n")
		b.WriteString("- Badges claimed: " + strconv.FormatInt(ev.Claimed, 10) +
			" / " + strconv.FormatInt(ev.Capacity, 10) + "\n")
		b.WriteString("- Status: " + status(ev) + "\n\n")
		if len(ev.Holders) > 0 {
			b.WriteString("## Badge holders\n\n")
			for _, h := range ev.Holders {
				b.WriteString("- `" + string(h) + "`\n")
			}
			b.WriteString("\n")
		}
		gate := "open claim"
		if ev.ClaimHash != "" {
			gate = "claim code required (ask the organizer)"
		}
		b.WriteString("Claim from the Actions tab with `ClaimBadge(" +
			strconv.FormatInt(ev.ID, 10) + `, "<code>")` + "` — " + gate + ".\n")
		return b.String()
	}
	var b strings.Builder
	b.WriteString("# 🎟️ TavernPass — event badges on Gno.land\n\n")
	b.WriteString("Create an event, share the link, attendees claim one " +
		"on-chain badge each. No spreadsheets, no fake check-ins.\n\n")
	if len(events) == 0 {
		b.WriteString("_No events yet. Create the first one from the Actions tab._\n")
		return b.String()
	}
	for _, ev := range events {
		b.WriteString("- [" + ev.Title + "](e/" + strconv.FormatInt(ev.ID, 10) +
			") — " + strconv.FormatInt(ev.Claimed, 10) + "/" +
			strconv.FormatInt(ev.Capacity, 10) + " badges · " + status(ev) + "\n")
	}
	return b.String()
}

func status(ev *Event) string {
	if !ev.Open {
		return "closed"
	}
	if ev.Claimed >= ev.Capacity {
		return "full"
	}
	return "open"
}
