// Package shura is community moderation that any Gno app can plug in.
//
// A report does not make content vanish. It opens a public case in a room.
// The room's members decide together (m-of-n), every vote is on the record,
// and the author can appeal to members who did not judge the first time.
//
// Moderation here only controls what an app shows. Nothing is deleted, and
// no money is involved.
package shura

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// Mode is how a room decides. A room only moves forward: Solo, then Council,
// then Open. This is the "start with the author as admin, then hand over"
// path asked for in gnolang/gno#3020.
type Mode int

const (
	Solo    Mode = iota // the owner decides alone, and says so publicly
	Council             // members appointed by the owner decide, m of n
	Open                // anyone can join, m of n
)

func (m Mode) String() string {
	switch m {
	case Solo:
		return "Solo"
	case Council:
		return "Council"
	}
	return "Open"
}

// Status is where a case stands.
type Status int

const (
	StatusOpen     Status = iota // waiting for a decision; content still shown
	StatusHidden                 // decided: hidden
	StatusKept                   // decided: kept
	StatusAppealed               // hidden, appeal under review
	StatusRestored               // appeal won: shown again
	StatusUpheld                 // appeal lost: stays hidden
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusHidden:
		return "Hidden"
	case StatusKept:
		return "Kept"
	case StatusAppealed:
		return "Appealed"
	case StatusRestored:
		return "Restored"
	}
	return "Upheld"
}

// hides reports whether content under a case in this status is hidden.
func (s Status) hides() bool {
	return s == StatusHidden || s == StatusAppealed || s == StatusUpheld
}

// Room is one moderation policy. An app points at a room by name.
type Room struct {
	Name    string
	About   string
	Owner   address
	Mode    Mode
	Quorum  int // votes on one side needed to decide (1 in Solo)
	Created int64
	Rules   []string // the room's rulebook; reports cite a rule by number
	Vouches int      // vouches a newcomer to an Open room needs before voting (0: none)

	members *avl.Tree // address string -> *Member
	cases   []int     // case IDs, oldest first
	latest  *avl.Tree // app + "|" + item -> latest case ID
	openBy  *avl.Tree // reporter -> number of open cases they started
	history []Entry   // room events: creation, members, graduation
}

// Member is a room member and their public report card.
type Member struct {
	Addr       address
	Since      int64
	Votes      int // ballots cast, both stages
	Hides      int // first-stage votes to hide
	Overturned int // hide votes later reversed on appeal
	Upheld     int // hide votes confirmed on appeal

	Pending  bool      // joined an Open room and still needs vouches to vote
	Vouchers []address // members who vouched for this one
	Gave     int       // vouches this member gave
}

// Case is one report, its decision and its appeal.
type Case struct {
	ID        int
	Room      string
	App       string // realm path of the app holding the content
	Item      string // the app's ID for the content
	Link      string
	Excerpt   string
	Author    address
	Reporters []address
	Rule      int // rule number cited by the reporter, 0 for "other"
	Reason    string
	Status    Status
	Opened    int64
	Decided   int64
	First     []Ballot // hide / keep
	Second    []Ballot // restore / uphold
	AppealBy  address
	AppealWhy string
	Board     bool // opened from a boards2 flag (boards2 cannot un-hide yet)
	Timeline  []Entry

	action func() // a held boards2 action, run if the case is decided "hide"
}

// Ballot is one vote with its public note.
type Ballot struct {
	Who    address
	Choice string
	Note   string
	At     int64
}

// Entry is one line of a public timeline.
type Entry struct {
	At   int64
	Who  address
	What string
}

func (c *Case) idString() string { return strconv.Itoa(c.ID) }

func (c *Case) isReporter(a address) bool {
	for _, r := range c.Reporters {
		if r == a {
			return true
		}
	}
	return false
}

func votedIn(bs []Ballot, a address) bool {
	for _, b := range bs {
		if b.Who == a {
			return true
		}
	}
	return false
}

func count(bs []Ballot, choice string) int {
	n := 0
	for _, b := range bs {
		if b.Choice == choice {
			n++
		}
	}
	return n
}
