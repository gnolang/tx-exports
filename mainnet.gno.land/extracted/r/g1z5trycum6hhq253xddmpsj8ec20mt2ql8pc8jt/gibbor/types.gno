package gibbor

import (
	"strconv"
	"strings"
	"time"
)

// Limits keep every write bounded in gas and storage deposit.
const (
	MaxGuardians           = 8
	MaxActivePerUser       = 3
	MaxEvidencePerIncident = 32
	MaxTimeline            = 64
	MaxAliasLen            = 32
	MaxLabelLen            = 64
	MaxNoteLen             = 280
	MaxProtecting          = 64
)

// Status is the life-cycle of an incident.
type Status int

const (
	StatusActive       Status = iota // SOS raised, nobody has answered yet
	StatusAcknowledged               // at least one guardian answered
	StatusSafe                       // the owner (or their relayer) closed it
)

func (s Status) String() string {
	switch s {
	case StatusActive:
		return "active"
	case StatusAcknowledged:
		return "help_coming"
	case StatusSafe:
		return "safe"
	}
	return "unknown"
}

// Badge is the human label used in Render.
func (s Status) Badge() string {
	switch s {
	case StatusActive:
		return "🔴 SOS active"
	case StatusAcknowledged:
		return "🟠 Help on the way"
	case StatusSafe:
		return "🟢 Safe"
	}
	return "⚪ Unknown"
}

// IsOpen reports whether the incident still needs attention.
func (s Status) IsOpen() bool {
	return s == StatusActive || s == StatusAcknowledged
}

// Guardian is a trusted contact who is alerted when their protectee
// raises an SOS, and who can answer on chain.
type Guardian struct {
	Addr  address
	Label string
	Since time.Time
}

// User is the on-chain profile of someone protected by Gibbor.
type User struct {
	Addr      address
	Alias     string
	Guardians []Guardian
	Relayer   address // optional device/back-end key allowed to act for this user
	Incidents []uint64
	Active    int
	Notarized int
	Walks     int // safe walks started
}

func (u *User) guardianIndex(g address) int {
	for i, gg := range u.Guardians {
		if gg.Addr == g {
			return i
		}
	}
	return -1
}

// IsGuardian reports whether g protects u.
func (u *User) IsGuardian(g address) bool {
	return u.guardianIndex(g) >= 0
}

// DisplayName returns the alias, or a shortened address.
func (u *User) DisplayName() string {
	if u.Alias != "" {
		return u.Alias
	}
	return shortAddr(u.Addr)
}

// Entry is one line of an incident timeline.
type Entry struct {
	Height int64
	Time   time.Time
	Actor  address
	Kind   string // sos | evidence | ack | location | safe
	Text   string
}

// Incident is an SOS raised by Owner.
type Incident struct {
	ID             uint64
	Owner          address
	Status         Status
	Note           string
	LocationCommit string // salted sha256 of the position, "" if none
	RevealedLat    string
	RevealedLon    string
	RevealedSalt   string
	Created        time.Time
	CreatedHeight  int64
	Resolved       time.Time
	Evidence       []string // sha256 digests, in anchoring order
	Timeline       []Entry
	Responders     []address // distinct guardians who answered
}

// IDString is the public identifier ("42").
func (inc *Incident) IDString() string {
	return strconv.FormatUint(inc.ID, 10)
}

// LocationRevealed reports whether the commitment has been opened.
func (inc *Incident) LocationRevealed() bool {
	return inc.RevealedLat != ""
}

func (inc *Incident) hasResponder(a address) bool {
	for _, r := range inc.Responders {
		if r == a {
			return true
		}
	}
	return false
}

func (inc *Incident) addEntry(actor address, kind, text string) {
	e := Entry{
		Height: currentHeight(),
		Time:   time.Now(),
		Actor:  actor,
		Kind:   kind,
		Text:   text,
	}
	if len(inc.Timeline) >= MaxTimeline {
		// Keep the first entry (the SOS itself) and drop the oldest update.
		inc.Timeline = append(inc.Timeline[:1], inc.Timeline[2:]...)
	}
	inc.Timeline = append(inc.Timeline, e)
}

// Evidence is the on-chain fingerprint of a file. The file itself never
// leaves the device that recorded it.
type Evidence struct {
	Hash      string
	Kind      string
	Label     string
	Incident  uint64 // 0 for a standalone notarisation
	Owner     address
	Submitter address // owner, or the owner's relayer
	Height    int64
	Time      time.Time
}

// addrList is a mutable list stored by pointer in an avl.Tree.
type addrList struct {
	list []address
}

func (l *addrList) add(a address) {
	for _, x := range l.list {
		if x == a {
			return
		}
	}
	l.list = append(l.list, a)
}

func (l *addrList) remove(a address) {
	for i, x := range l.list {
		if x == a {
			l.list = append(l.list[:i], l.list[i+1:]...)
			return
		}
	}
}

// parseIncidentID accepts "42" or "#42".
func parseIncidentID(s string) (uint64, bool) {
	s = strings.TrimPrefix(strings.TrimSpace(s), "#")
	if s == "" || len(s) > 12 {
		return 0, false
	}
	id, err := strconv.ParseUint(s, 10, 64)
	if err != nil || id == 0 {
		return 0, false
	}
	return id, true
}

// incidentKey zero-pads ids so the avl tree iterates in creation order.
func incidentKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) < 12 {
		s = strings.Repeat("0", 12-len(s)) + s
	}
	return s
}
