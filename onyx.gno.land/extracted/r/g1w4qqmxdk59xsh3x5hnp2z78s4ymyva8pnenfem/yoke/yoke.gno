package yoke

// Yoke — an atomic swap between two named parties: the proposer fixes what they
// give, what they want, and the height by which the other side must accept.
//
// Four choices decide whether the deadline means anything, and each one is
// reversed in a copy of this realm as an injected defect, with a test that must go
// red:
//
//   * the deadline is stamped when the swap is proposed. Recomputed from the
//     current height every time it is read, it moves with the clock and never
//     arrives: no swap could ever be too late, which is the same as no deadline.
//   * only the named counterparty may accept. A swap anyone may accept is a public
//     offer, which is a different object with a different counterparty risk.
//   * a swap settles exactly once. A second accept moves the same two amounts a
//     second time; the row is the record of the first one.
//   * the deadline is inclusive and its refusal is a panic. Accepting at the
//     deadline works, one block later it does not, and a silent no-op would report
//     success without swapping anything.
//
// The swap moves no real coins: it is a book of obligations. Completion records
// who accepted and at which height, so the subject under test is the state machine
// rather than a coin transfer.

import (
	"strconv"

	"chain/runtime"
)

// Window is how many blocks a proposed swap stays open.
const Window = 20

// Swap is one proposed exchange of two amounts between two named parties.
type Swap struct {
	ID           string
	Proposer     string
	Counterparty string
	Give         int64
	Want         int64
	Deadline     int64
	Accepted     bool
	Cancelled    bool
	SettledAt    int64
}

var swaps []Swap

func findS(id string) int {
	for i := 0; i < len(swaps); i++ {
		if swaps[i].ID == id {
			return i
		}
	}
	return -1
}

func mustS(id string) int {
	i := findS(id)
	if i < 0 {
		panic("yoke: no such swap: " + id)
	}
	return i
}

// Propose names both parties and both amounts, and stamps the deadline once.
func Propose(cur realm, id string, counterparty string, give int64, want int64) {
	if id == "" {
		panic("yoke: empty swap id")
	}
	if findS(id) >= 0 {
		panic("yoke: that swap already exists: " + id)
	}
	if counterparty == "" {
		panic("yoke: empty counterparty")
	}
	p := cur.Previous().Address().String()
	if counterparty == p {
		panic("yoke: a swap needs two parties")
	}
	if give <= 0 || want <= 0 {
		panic("yoke: the amounts must be positive")
	}
	swaps = append(swaps, Swap{ID: id, Proposer: p, Counterparty: counterparty,
		Give: give, Want: want, Deadline: runtime.ChainHeight() + Window})
}

// Accept settles the swap. The caller must be the counterparty, the swap must still
// be open, and the height must not be past the deadline.
func Accept(cur realm, id string) {
	i := mustS(id)
	who := cur.Previous().Address().String()
	if who != swaps[i].Counterparty {
		panic("yoke: only the named counterparty may accept")
	}
	if swaps[i].Cancelled {
		panic("yoke: that swap was cancelled")
	}
	if swaps[i].Accepted {
		panic("yoke: that swap has already settled")
	}
	if runtime.ChainHeight() > swaps[i].Deadline {
		panic("yoke: the deadline has passed")
	}
	swaps[i].Accepted = true
	swaps[i].SettledAt = runtime.ChainHeight()
}

// Cancel withdraws an open swap. Either party may, and neither may after it settled.
func Cancel(cur realm, id string) {
	i := mustS(id)
	who := cur.Previous().Address().String()
	if who != swaps[i].Proposer && who != swaps[i].Counterparty {
		panic("yoke: only a party to the swap may cancel it")
	}
	if swaps[i].Accepted {
		panic("yoke: a settled swap cannot be cancelled")
	}
	if swaps[i].Cancelled {
		panic("yoke: that swap was already cancelled")
	}
	swaps[i].Cancelled = true
}

// ---- reads, all computed from the rows -------------------------------------

func SwapCount() int { return len(swaps) }

func Exists(id string) bool { return findS(id) >= 0 }

func At(i int) string {
	if i < 0 || i >= len(swaps) {
		return ""
	}
	return swaps[i].ID
}

func ProposerOf(id string) string {
	i := findS(id)
	if i < 0 {
		return ""
	}
	return swaps[i].Proposer
}

func CounterpartyOf(id string) string {
	i := findS(id)
	if i < 0 {
		return ""
	}
	return swaps[i].Counterparty
}

func GiveOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return swaps[i].Give
}

func WantOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return swaps[i].Want
}

// DeadlineOf is the height stamped at proposal, never recomputed.
func DeadlineOf(id string) int64 {
	i := findS(id)
	if i < 0 {
		return 0
	}
	return swaps[i].Deadline
}

// StateOf is "open", "done" or "cancelled"; an unknown id is "".
func StateOf(id string) string {
	i := findS(id)
	if i < 0 {
		return ""
	}
	if swaps[i].Accepted {
		return "done"
	}
	if swaps[i].Cancelled {
		return "cancelled"
	}
	return "open"
}

// Expired reports whether an open swap can no longer be accepted. It compares the
// stamped deadline to the chain height; it never recomputes the deadline.
func Expired(id string) bool {
	i := findS(id)
	if i < 0 {
		return true
	}
	if swaps[i].Accepted || swaps[i].Cancelled {
		return false
	}
	return runtime.ChainHeight() > swaps[i].Deadline
}

// OpenCount is the number of swaps still open, recomputed from the rows.
func OpenCount() int {
	n := 0
	for i := 0; i < len(swaps); i++ {
		if !swaps[i].Accepted && !swaps[i].Cancelled {
			n++
		}
	}
	return n
}

// SettledVolume is the sum of both legs over the swaps that were accepted.
func SettledVolume() int64 {
	var v int64
	for i := 0; i < len(swaps); i++ {
		if swaps[i].Accepted {
			v = v + swaps[i].Give + swaps[i].Want
		}
	}
	return v
}

// Render is the markdown view gnoweb shows.
func Render(path string) string {
	s := "# Yoke\n\nAtomic swaps between two named parties, with a deadline stamped at proposal.\n\n"
	if len(swaps) == 0 {
		return s + "No swaps yet.\n"
	}
	for i := 0; i < len(swaps); i++ {
		v := swaps[i]
		s += "## " + v.ID + "\n\n"
		s += "| field | value |\n|---|---|\n"
		s += "| proposer | " + v.Proposer + " |\n"
		s += "| counterparty | " + v.Counterparty + " |\n"
		s += "| gives | " + strconv.FormatInt(v.Give, 10) + " |\n"
		s += "| wants | " + strconv.FormatInt(v.Want, 10) + " |\n"
		s += "| deadline | " + strconv.FormatInt(v.Deadline, 10) + " |\n"
		s += "| state | " + StateOf(v.ID) + " |\n\n"
	}
	return s
}
