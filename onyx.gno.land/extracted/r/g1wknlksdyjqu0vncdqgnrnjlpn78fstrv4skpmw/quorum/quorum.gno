package quorum

// Quorum — an approval round whose majority is computed from a roster that
// freezes the moment the first vote is cast.
//
// Three choices decide whether an approval round means anything:
//
//   * the threshold must be computed from the roster the round started with.
//     A round that keeps letting people join changes its own threshold after
//     the votes are in: three approvals against a roster of five is a majority,
//     and the same three approvals against a roster of nine is not.
//   * the roster freezes at the first approval, not at open. Joining before
//     anybody votes is ordinary; joining after the first vote would let the
//     majority be redefined by the side that is currently winning.
//   * "passed" must be computed from the live approvals. Caching a high-water
//     mark makes a revoked vote invisible: the round stays passed after the
//     approval that carried it is gone.
//
// Each of those has a test that fails when the choice is reversed, and each was
// injected as a defect to prove the test fails.

import (
	"strconv"
)

const MaxRoster = 256

// Proposal is one round.
type Proposal struct {
	ID        string
	Roster    []string
	Approved  []string
	Frozen    bool
	HighWater int // the largest approval count ever reached (see Passed)
}

var props []Proposal

func findP(id string) int {
	for i := 0; i < len(props); i++ {
		if props[i].ID == id {
			return i
		}
	}
	return -1
}

func mustP(id string) int {
	i := findP(id)
	if i < 0 {
		panic("quorum: no such proposal: " + id)
	}
	return i
}

func inList(l []string, who string) int {
	for i := 0; i < len(l); i++ {
		if l[i] == who {
			return i
		}
	}
	return -1
}

// Open starts a round. A round starts with an empty roster: membership is
// claimed by Join, and the roster is frozen by the first Approve.
func Open(cur realm, id string) {
	if id == "" {
		panic("quorum: empty proposal id")
	}
	if findP(id) >= 0 {
		panic("quorum: that proposal already exists: " + id)
	}
	props = append(props, Proposal{ID: id})
}

// Join adds the caller to the roster. It is refused once the round is frozen:
// after the first approval the threshold belongs to the people who were there
// when the vote started.
func Join(cur realm, id string) {
	i := mustP(id)
	who := cur.Previous().Address().String()
	if props[i].Frozen {
		panic("quorum: the roster is frozen once a vote has been cast")
	}
	if inList(props[i].Roster, who) >= 0 {
		panic("quorum: already on the roster")
	}
	if len(props[i].Roster) >= MaxRoster {
		panic("quorum: roster is full")
	}
	props[i].Roster = append(props[i].Roster, who)
}

// Approve records the caller's vote. The first approval freezes the roster.
// One member, one vote: a second approval from the same member is refused
// rather than counted again.
func Approve(cur realm, id string) {
	i := mustP(id)
	who := cur.Previous().Address().String()
	if inList(props[i].Roster, who) < 0 {
		panic("quorum: not on the roster")
	}
	if inList(props[i].Approved, who) >= 0 {
		panic("quorum: already approved")
	}
	props[i].Frozen = true
	props[i].Approved = append(props[i].Approved, who)
	if len(props[i].Approved) > props[i].HighWater {
		props[i].HighWater = len(props[i].Approved)
	}
}

// Revoke withdraws the caller's approval. A round that was carried by it stops
// being passed until somebody else approves — because Passed is computed from
// the live approvals and from nothing else.
func Revoke(cur realm, id string) {
	i := mustP(id)
	who := cur.Previous().Address().String()
	j := inList(props[i].Approved, who)
	if j < 0 {
		panic("quorum: nothing to revoke")
	}
	props[i].Approved = append(props[i].Approved[:j], props[i].Approved[j+1:]...)
}

// Threshold is the number of approvals a round needs: a strict majority of the
// frozen roster. Before the first approval there is no frozen roster, and the
// threshold is reported as 0 ("not defined yet") rather than guessed.
func Threshold(id string) int {
	i := findP(id)
	if i < 0 || !props[i].Frozen {
		return 0
	}
	return len(props[i].Roster)/2 + 1
}

// Passed is computed, never stored.
func Passed(id string) bool {
	i := findP(id)
	if i < 0 || !props[i].Frozen {
		return false
	}
	return len(props[i].Approved) >= Threshold(id)
}

// HasPassedEver reports whether the round has ever been passed. It is a
// separate, explicitly named read so that nobody mistakes it for Passed.
func HasPassedEver(id string) bool {
	i := findP(id)
	if i < 0 || !props[i].Frozen {
		return false
	}
	return props[i].HighWater >= Threshold(id)
}

// ---- reads -----------------------------------------------------------------

func ProposalCount() int { return len(props) }

func Exists(id string) bool { return findP(id) >= 0 }

func MemberCount(id string) int {
	i := findP(id)
	if i < 0 {
		return 0
	}
	return len(props[i].Roster)
}

func ApprovalCount(id string) int {
	i := findP(id)
	if i < 0 {
		return 0
	}
	return len(props[i].Approved)
}

func IsFrozen(id string) bool {
	i := findP(id)
	return i >= 0 && props[i].Frozen
}

func IsMember(id string, who string) bool {
	i := findP(id)
	if i < 0 {
		return false
	}
	return inList(props[i].Roster, who) >= 0
}

func HasApproved(id string, who string) bool {
	i := findP(id)
	if i < 0 {
		return false
	}
	return inList(props[i].Approved, who) >= 0
}

func At(i int) string {
	if i < 0 || i >= len(props) {
		return ""
	}
	return props[i].ID
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Quorum\n\nAn approval round whose majority is computed from a frozen roster.\n\n"
	if len(props) == 0 {
		return s + "No proposals yet.\n"
	}
	for i := 0; i < len(props); i++ {
		p := props[i]
		frozen := "no"
		if p.Frozen {
			frozen = "yes"
		}
		passed := "no"
		if Passed(p.ID) {
			passed = "yes"
		}
		s += "## " + p.ID + "\n\n"
		s += "| field | value |\n|---|---|\n"
		s += "| roster | " + strconv.Itoa(len(p.Roster)) + " |\n"
		s += "| approvals | " + strconv.Itoa(len(p.Approved)) + " |\n"
		s += "| threshold | " + strconv.Itoa(Threshold(p.ID)) + " |\n"
		s += "| frozen | " + frozen + " |\n"
		s += "| passed | " + passed + " |\n\n"
		for j := 0; j < len(p.Roster); j++ {
			mark := " "
			if inList(p.Approved, p.Roster[j]) >= 0 {
				mark = "x"
			}
			s += "- [" + mark + "] " + p.Roster[j] + "\n"
		}
		s += "\n"
	}
	return s
}
