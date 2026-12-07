package seatbond

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// All money is native ugnot. At most 128 registrations per event bounds refunds.
type Entry struct {
	Who           address
	State, Commit string
}
type Event struct {
	ID                            int
	CodeLength                    int
	RevealDeadline                int64
	Organizer                     address
	Title, Description, Location  string
	Capacity                      int
	Deposit, Deadline, Start, End int64
	Rule, CodeHash, Status        string
	Entries                       []Entry
}
type Reputation struct{ Attended, Missed, Hosted, Finished, RateSum, Unrevealed int }

var events []Event
var reputations = make(map[string]Reputation)

func now() int64 { return time.Now().Unix() }
func require(ok bool, message string) {
	if !ok {
		panic(message)
	}
}
func caller(paid bool, rlm realm) address {
	require(rlm.Previous().IsUserCall(), "direct user call required")
	if !paid {
		require(len(unsafe.OriginSend()) == 0, "do not attach funds")
	}
	return rlm.Previous().Address()
}
func event(id int) *Event {
	require(id > 0 && id <= len(events), "event not found")
	return &events[id-1]
}
func active(e *Event) { require(e.Status == "open", "event is closed") }
func pay(cur realm, who address, amount int64) {
	if amount > 0 {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin("ugnot", amount)))
	}
}

// HashCode commits to decimalID + ":" + code. Never query a live private code.
func HashCode(id int, code string) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(id) + ":" + code))
	return hex.EncodeToString(sum[:])
}
func NextID() int { return len(events) + 1 }

// expectedID prevents another creation from silently invalidating the commitment.
func Create(cur realm, expectedID int, title, description, location string, capacity int, deposit, deadline, start, end, revealDeadline int64, rule, codeHash string, codeLength int) int {
	who := caller(false, cur)
	require(codeLength >= 16 && codeLength <= 256, "code length must be 16 to 256 bytes")
	if revealDeadline == 0 {
		revealDeadline = end + 86400
	}
	require(revealDeadline > end && revealDeadline-end <= 604800, "invalid reveal deadline")
	require(expectedID == NextID(), "event ID changed; recompute commitment")
	require(len(strings.TrimSpace(title)) > 0 && len(title) <= 100 && len(description) <= 2000 && len(location) > 0 && len(location) <= 300, "invalid event text")
	require(capacity > 0 && capacity <= 64 && deposit > 0 && deposit <= 1000000000, "invalid capacity or deposit")
	require(now() < deadline && deadline <= start && start < end, "invalid schedule")
	require(rule == "" || rule == "split" || rule == "organizer", "invalid distribution rule")
	decoded, err := hex.DecodeString(codeHash)
	require(err == nil && len(decoded) == 32, "invalid SHA256 commitment")
	if rule == "" {
		rule = "split"
	}
	events = append(events, Event{ID: expectedID, Organizer: who, Title: title, Description: description, Location: location, Capacity: capacity, Deposit: deposit, Deadline: deadline, Start: start, End: end, Rule: rule, CodeHash: strings.ToLower(codeHash), Status: "open", CodeLength: codeLength, RevealDeadline: revealDeadline})
	r := reputations[string(who)]
	r.Hosted++
	reputations[string(who)] = r
	return expectedID
}
func seats(e *Event) int {
	n := 0
	for _, x := range e.Entries {
		if x.State == "reserved" || x.State == "attended" {
			n++
		}
	}
	return n
}
func entry(e *Event, who address) int {
	for i, x := range e.Entries {
		if x.Who == who && x.State != "withdrawn" {
			return i
		}
	}
	return -1
}
func Join(cur realm, id int) {
	who := caller(true, cur)
	e := event(id)
	active(e)
	require(now() < e.Deadline, "registration closed")
	require(entry(e, who) < 0, "already registered")
	require(len(e.Entries) < 128, "registration history full")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == e.Deposit, "send exactly the published deposit")
	runtime.AssertOriginCall()
	state := "reserved"
	if seats(e) >= e.Capacity {
		state = "waitlist"
	}
	e.Entries = append(e.Entries, Entry{Who: who, State: state})
}
func Withdraw(cur realm, id int) {
	who := caller(false, cur)
	e := event(id)
	active(e)
	require(now() < e.Deadline, "withdrawal closed")
	i := entry(e, who)
	require(i >= 0, "not registered")
	wasSeat := e.Entries[i].State == "reserved"
	e.Entries[i].State = "withdrawn"
	if wasSeat {
		for j, x := range e.Entries {
			if x.State == "waitlist" {
				e.Entries[j].State = "reserved"
				break
			}
		}
	}
	pay(cur, who, e.Deposit)
}

// CheckIn records or replaces one address-bound commitment; no funds move yet.
func CheckIn(cur realm, id int, commit string) {
	who := caller(false, cur)
	e := event(id)
	active(e)
	require(now() >= e.Start && now() < e.End, "outside check-in window")
	i := entry(e, who)
	require(i >= 0, "not registered")
	require(e.Entries[i].State == "reserved", "not a seat holder")
	decoded, err := hex.DecodeString(commit)
	require(err == nil && len(decoded) == 32, "invalid check-in commitment")
	e.Entries[i].Commit = strings.ToLower(commit)
}
func HashCheckIn(id int, code, who string) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(id) + ":" + code + ":" + who))
	return hex.EncodeToString(sum[:])
}

// Only the host reveals, strictly after commitments close and before the deadline.
func Reveal(cur realm, id int, code string) {
	who := caller(false, cur)
	e := event(id)
	active(e)
	require(who == e.Organizer, "only organizer can reveal")
	require(now() >= e.End && now() < e.RevealDeadline, "outside reveal window")
	require(len(code) == e.CodeLength && len(code) >= 16, "incorrect code length")
	require(HashCode(id, code) == e.CodeHash, "incorrect reveal code")
	settle(cur, id, code)
}
func Refund(cur realm, id int) {
	caller(false, cur)
	e := event(id)
	active(e)
	require(now() >= e.RevealDeadline, "reveal deadline not reached")
	e.Status = "refunded"
	r := reputations[string(e.Organizer)]
	r.Unrevealed++
	reputations[string(e.Organizer)] = r
	var refunds []address
	for i, x := range e.Entries {
		if x.State == "reserved" || x.State == "waitlist" {
			refunds = append(refunds, x.Who)
			e.Entries[i].State = "refunded"
		}
	}
	for _, who := range refunds {
		pay(cur, who, e.Deposit)
	}
}

// Split dust goes to the last attendee in registration order. If nobody attends,
// no-show deposits go to the organizer. Waitlisted entries always get a refund.
func settle(cur realm, id int, code string) {
	e := event(id)
	active(e)

	e.Status = "settled"
	var attendees []address
	var waiting []address
	missed := 0
	for i, x := range e.Entries {
		if x.State == "reserved" && x.Commit == HashCheckIn(id, code, string(x.Who)) {
			e.Entries[i].State = "attended"
			x.State = "attended"
			r := reputations[string(x.Who)]
			r.Attended++
			reputations[string(x.Who)] = r
		}
		if x.State == "attended" {
			attendees = append(attendees, x.Who)
		}
		if x.State == "reserved" {
			missed++
			e.Entries[i].State = "missed"
			r := reputations[string(x.Who)]
			r.Missed++
			reputations[string(x.Who)] = r
		}
		if x.State == "waitlist" {
			waiting = append(waiting, x.Who)
			e.Entries[i].State = "refunded"
		}
	}
	r := reputations[string(e.Organizer)]
	r.Finished++
	total := len(attendees) + missed
	if total > 0 {
		r.RateSum += len(attendees) * 100 / total
	}
	reputations[string(e.Organizer)] = r
	for _, who := range attendees {
		pay(cur, who, e.Deposit)
	}
	for _, who := range waiting {
		pay(cur, who, e.Deposit)
	}
	pool := int64(missed) * e.Deposit
	if e.Rule == "organizer" || len(attendees) == 0 {
		pay(cur, e.Organizer, pool)
		return
	}
	share := pool / int64(len(attendees))
	dust := pool % int64(len(attendees))
	for i, who := range attendees {
		amount := share
		if i == len(attendees)-1 {
			amount += dust
		}
		pay(cur, who, amount)
	}
}
func Cancel(cur realm, id int) {
	who := caller(false, cur)
	e := event(id)
	active(e)
	require(who == e.Organizer, "only organizer can cancel")
	require(now() < e.Start, "event already started")
	e.Status = "cancelled"
	var refunds []address
	for i, x := range e.Entries {
		if x.State == "reserved" || x.State == "waitlist" {
			refunds = append(refunds, x.Who)
			e.Entries[i].State = "refunded"
		}
	}
	for _, who := range refunds {
		pay(cur, who, e.Deposit)
	}
}
