package delegram

// Delegram — transitive vote delegation whose every chain is cycle-free and
// length-bounded, so "who ends up voting with this weight" always has an answer.
//
// Delegation is transitive: if A delegates to B and B to C, then C votes with
// the weight of all three and B votes with none of it. Two failure modes decide
// whether a tally taken from this contract can be trusted:
//
//   * a cycle (A→B→A) makes "the address that ends up voting" undefined: every
//     naive tally either diverges or silently stops after an arbitrary number of
//     steps. The write path refuses to create one, and every read walks with a
//     bound so a cycle could not hang it even if one existed.
//   * an unbounded chain makes the tally an unbounded walk and lets one address
//     hide its weight behind a chain nobody can follow by hand. After every
//     write the chain length of every voter is recomputed; if any chain is longer
//     than MaxDepth the write is reverted.
//
// Seated weight is conserved: delegating moves weight along a chain, it never
// creates or destroys it, and the invariant is checked by a test.

import (
	"strconv"

	"chain/runtime/unsafe"
)

// MaxDepth is the longest allowed chain, counted in delegation edges from a
// voter to the address that finally votes.
const MaxDepth = 8

// Voter is one seated address. Delegate is empty when the voter votes directly.
type Voter struct {
	Addr     string
	Weight   int64
	Delegate string
}

var (
	chair  string
	voters []Voter
)

func indexOf(a string) int {
	for i := 0; i < len(voters); i++ {
		if voters[i].Addr == a {
			return i
		}
	}
	return -1
}

// Seat adds a voter with a weight. The first caller becomes the chair and is the
// only address allowed to seat anyone else — a registry that lets anyone seat an
// arbitrary address with an arbitrary weight is not a registry.
func Seat(cur realm, addr string, weight int64) int {
	if addr == "" {
		panic("delegram: empty address")
	}
	if weight <= 0 {
		panic("delegram: weight must be positive")
	}
	who := unsafe.CurrentRealm().Address().String()
	if chair == "" {
		chair = who
	}
	if who != chair {
		panic("delegram: only the chair can seat a voter")
	}
	if indexOf(addr) >= 0 {
		panic("delegram: address already seated")
	}
	voters = append(voters, Voter{Addr: addr, Weight: weight})
	return len(voters) - 1
}

// walk returns the number of edges from start to a terminal address, and whether
// the walk closed a cycle. The bound keeps it finite even on corrupt state.
func walk(start int) (int, bool) {
	n := 0
	at := start
	for {
		d := voters[at].Delegate
		if d == "" {
			return n, false
		}
		at = indexOf(d)
		if at < 0 {
			return n, false
		}
		n++
		if at == start {
			return n, true
		}
		if n > MaxDepth+1 {
			return n, true
		}
	}
}

// Delegate points the caller's weight at another seated voter. The new edge is
// applied, every chain is re-checked, and the edge is reverted if any chain has
// a cycle or is longer than MaxDepth — so the invariant holds after every write,
// not merely for the caller's own chain.
func Delegate(cur realm, to string) {
	who := unsafe.CurrentRealm().Address().String()
	k := indexOf(who)
	if k < 0 {
		panic("delegram: caller is not seated")
	}
	if to == who {
		panic("delegram: cannot delegate to self")
	}
	if indexOf(to) < 0 {
		panic("delegram: delegate is not seated")
	}
	old := voters[k].Delegate
	voters[k].Delegate = to
	for i := 0; i < len(voters); i++ {
		n, cyc := walk(i)
		if cyc {
			voters[k].Delegate = old
			panic("delegram: delegation would form a cycle")
		}
		if n > MaxDepth {
			voters[k].Delegate = old
			panic("delegram: delegation chain would exceed MaxDepth")
		}
	}
}

// Undelegate removes the caller's edge; the caller votes directly again.
func Undelegate(cur realm) {
	k := indexOf(unsafe.CurrentRealm().Address().String())
	if k < 0 {
		panic("delegram: caller is not seated")
	}
	voters[k].Delegate = ""
}

// TerminalOf is the address that finally votes the weight of addr. It is addr
// itself when the voter has no delegate.
func TerminalOf(addr string) string {
	k := indexOf(addr)
	if k < 0 {
		return ""
	}
	at := k
	for i := 0; i <= len(voters); i++ {
		if voters[at].Delegate == "" {
			return voters[at].Addr
		}
		nx := indexOf(voters[at].Delegate)
		if nx < 0 {
			return voters[at].Addr
		}
		at = nx
	}
	return voters[at].Addr
}

// WeightOf is the weight that actually votes at addr: its own, plus the weight
// of every voter whose chain ends there. A voter that delegated away has 0.
func WeightOf(addr string) int64 {
	if indexOf(addr) < 0 {
		return 0
	}
	var sum int64
	for i := 0; i < len(voters); i++ {
		if TerminalOf(voters[i].Addr) == addr {
			sum += voters[i].Weight
		}
	}
	return sum
}

// ---- reads ----------------------------------------------------------------

func Chair() string { return chair }

func VoterCount() int { return len(voters) }

func AddrAt(i int) string {
	if i < 0 || i >= len(voters) {
		return ""
	}
	return voters[i].Addr
}

func WeightAt(i int) int64 {
	if i < 0 || i >= len(voters) {
		return 0
	}
	return voters[i].Weight
}

func DelegateOf(addr string) string {
	k := indexOf(addr)
	if k < 0 {
		return ""
	}
	return voters[k].Delegate
}

// TotalSeated is the sum of the seated weights, independent of delegation.
func TotalSeated() int64 {
	var sum int64
	for i := 0; i < len(voters); i++ {
		sum += voters[i].Weight
	}
	return sum
}

// VotingWeight is the sum of WeightOf over every voter: the weight that will be
// cast. It must equal TotalSeated, and a test asserts it after every mutation.
func VotingWeight() int64 {
	var sum int64
	for i := 0; i < len(voters); i++ {
		sum += WeightOf(voters[i].Addr)
	}
	return sum
}

// ---- view -----------------------------------------------------------------

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}

func Render(path string) string {
	s := "# Delegram\n\nA seated voter may hand their weight to another seated voter; the weight\n"
	s += "travels to the end of the chain. Chains are cycle-free and at most " +
		strconv.Itoa(MaxDepth) + " edges long.\n\n"
	s += "* chair: " + short(chair) + "\n"
	s += "* seated: " + strconv.Itoa(len(voters)) + "   total weight: " +
		strconv.FormatInt(TotalSeated(), 10) + "\n\n"
	if len(voters) == 0 {
		s += "Nobody seated yet.\n"
		return s
	}
	s += "| voter | weight | delegates to | chain end | votes with |\n"
	s += "| --- | --- | --- | --- | --- |\n"
	for i := 0; i < len(voters); i++ {
		d := voters[i].Delegate
		if d == "" {
			d = "—"
		} else {
			d = short(d)
		}
		s += "| " + short(voters[i].Addr) + " | " + strconv.FormatInt(voters[i].Weight, 10) +
			" | " + d + " | " + short(TerminalOf(voters[i].Addr)) + " | " +
			strconv.FormatInt(WeightOf(voters[i].Addr), 10) + " |\n"
	}
	s += "\nVoting weight equals seated weight: " + strconv.FormatInt(VotingWeight(), 10) +
		" == " + strconv.FormatInt(TotalSeated(), 10) + ".\n"
	return s
}
