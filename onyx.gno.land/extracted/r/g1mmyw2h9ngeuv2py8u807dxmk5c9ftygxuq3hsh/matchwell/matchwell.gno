package matchwell

// Matchwell — a quadratic-funding round that allocates a matching pool from
// small contributions.
//
// The matching formula is the one from quadratic funding: a project's support is
// the square of the sum of the square roots of its contributors' totals, and its
// matching is that square minus the contributions themselves:
//
//	match(p) = ( Σ_i sqrt(c_i) )² − Σ_i c_i
//
// Three implementation decisions decide whether the number the contract reports
// is the number the formula promises, and each has a test:
//
//   * the square root is integer and exact, computed by Newton's method on int64.
//     A float square root rounded to an int reports a match that the formula
//     does not support, and the error grows with the size of the round.
//   * a contributor's contributions are summed per address *before* the square
//     root. Taking a root per transfer lets one address multiply its influence by
//     splitting a transfer in two, which is precisely the effect QF is supposed
//     to make expensive, so the contract must not hand it out for free.
//   * the pool is split by largest remainder, in integer arithmetic, so the
//     allocations always sum to the pool exactly — no dust, and no project is
//     rounded down while the leftover sits unassigned.
//
// Identity is not solved here: the per-address aggregation bounds the effect to
// one voice per funded address, and nothing stops an address-per-wallet farmer.

import (
	"strconv"

	"chain/runtime/unsafe"
)

type Project struct {
	Owner string
	Name  string
}

// Contribution is a contributor's running total to one project, kept aggregated
// so the square root is taken once per address.
type Contribution struct {
	By     string
	Amount int64
}

var (
	label    string
	pool     int64
	projects []Project
	contrib  [][]Contribution
	closed   bool
	settled  bool
	alloc    []int64
	matched  []int64
	spent    int64
)

// Isqrt is the integer square root: the largest r with r*r <= n.
// Newton's iteration from above; every step stays in int64 for n up to 2^62.
func Isqrt(n int64) int64 {
	if n < 0 {
		panic("matchwell: square root of a negative number")
	}
	if n < 2 {
		return n
	}
	// Start above the root: 1 << 32 covers int64 magnitudes.
	x := int64(1) << 32
	for {
		y := (x + n/x) / 2
		if y >= x {
			return x
		}
		x = y
	}
}

// Init starts a round. It can be called once; the caller is recorded only in the
// label, because the round has no privileged operator after this point.
func Init(cur realm, roundLabel string, matchingPool int64) {
	if len(projects) > 0 || pool != 0 {
		panic("matchwell: round already initialised")
	}
	if matchingPool <= 0 {
		panic("matchwell: the matching pool must be positive")
	}
	label = roundLabel
	pool = matchingPool
}

func mustOpen() {
	if settled {
		panic("matchwell: round already settled")
	}
	if closed {
		panic("matchwell: round is closed")
	}
}

func projectExists(pid int) {
	if pid < 0 || pid >= len(projects) {
		panic("matchwell: no such project: " + strconv.Itoa(pid))
	}
}

// Register adds a project to the round. The registrant is recorded as the owner
// but gets no special power: no closing, no veto, no withdrawal.
func Register(cur realm, name string) int {
	if settled || closed {
		panic("matchwell: round is not open")
	}
	if name == "" {
		panic("matchwell: empty project name")
	}
	for i := 0; i < len(projects); i++ {
		if projects[i].Name == name {
			panic("matchwell: project already registered: " + name)
		}
	}
	owner := unsafe.CurrentRealm().Address().String()
	projects = append(projects, Project{Owner: owner, Name: name})
	contrib = append(contrib, nil)
	alloc = append(alloc, 0)
	matched = append(matched, 0)
	return len(projects) - 1
}

// Fund adds amount to project pid on behalf of the caller. The caller's own row
// is updated in place, so the aggregation rule is enforced by construction.
func Fund(cur realm, pid int, amount int64) {
	mustOpen()
	projectExists(pid)
	if amount <= 0 {
		panic("matchwell: a contribution must be positive")
	}
	by := unsafe.CurrentRealm().Address().String()
	rows := contrib[pid]
	for i := 0; i < len(rows); i++ {
		if rows[i].By == by {
			rows[i].Amount += amount
			return
		}
	}
	contrib[pid] = append(contrib[pid], Contribution{By: by, Amount: amount})
}

// Close ends contributions. Anyone may close: the round has no operator, and
// closing earlier only shrinks the pool of contributions.
func Close(cur realm) {
	if settled {
		panic("matchwell: round already settled")
	}
	if closed {
		panic("matchwell: round already closed")
	}
	closed = true
}

// Settle computes every project's raw match and splits the pool by largest
// remainder. Anyone may call it once the round is closed.
func Settle(cur realm) {
	if settled {
		panic("matchwell: round already settled")
	}
	if !closed {
		panic("matchwell: settle before close")
	}
	settled = true

	raw := make([]int64, len(projects))
	var total int64
	for pid := 0; pid < len(projects); pid++ {
		m := MatchRaw(pid)
		raw[pid] = m
		matched[pid] = m
		total += m
	}
	if total == 0 {
		spent = 0
		return
	}
	// floor share, then hand the remainder out by largest fractional part,
	// ties to the lower project id. Integer only: rem_p = pool*raw_p % total.
	rem := make([]int64, len(projects))
	var given int64
	for pid := 0; pid < len(projects); pid++ {
		q := (pool * raw[pid]) / total
		alloc[pid] = q
		given += q
		rem[pid] = (pool * raw[pid]) % total
	}
	left := pool - given
	for k := int64(0); k < left; k++ {
		best := -1
		for pid := 0; pid < len(projects); pid++ {
			if rem[pid] < 0 {
				continue
			}
			if best < 0 || rem[pid] > rem[best] {
				best = pid
			}
		}
		if best < 0 {
			break
		}
		alloc[best]++
		rem[best] = -1
	}
	spent = given + left
}

// MatchRaw is the quadratic-funding match for one project, before the pool is
// split: (Σ sqrt(c_i))² − Σ c_i with integer square roots.
func MatchRaw(pid int) int64 {
	if pid < 0 || pid >= len(projects) {
		return 0
	}
	var sumSqrt int64
	var sum int64
	rows := contrib[pid]
	for i := 0; i < len(rows); i++ {
		sumSqrt += Isqrt(rows[i].Amount)
		sum += rows[i].Amount
	}
	return sumSqrt*sumSqrt - sum
}

// ---- reads ----------------------------------------------------------------

func Label() string { return label }

func Pool() int64 { return pool }

func ProjectCount() int { return len(projects) }

func NameOf(pid int) string {
	if pid < 0 || pid >= len(projects) {
		return ""
	}
	return projects[pid].Name
}

func OwnerOf(pid int) string {
	if pid < 0 || pid >= len(projects) {
		return ""
	}
	return projects[pid].Owner
}

func SupporterCount(pid int) int {
	if pid < 0 || pid >= len(projects) {
		return 0
	}
	return len(contrib[pid])
}

func SupporterAt(pid, j int) string {
	if pid < 0 || pid >= len(projects) || j < 0 || j >= len(contrib[pid]) {
		return ""
	}
	return contrib[pid][j].By
}

func GivenAt(pid, j int) int64 {
	if pid < 0 || pid >= len(projects) || j < 0 || j >= len(contrib[pid]) {
		return 0
	}
	return contrib[pid][j].Amount
}

// TotalOf is the sum of a project's contributions, as stored.
func TotalOf(pid int) int64 {
	if pid < 0 || pid >= len(projects) {
		return 0
	}
	var t int64
	for i := 0; i < len(contrib[pid]); i++ {
		t += contrib[pid][i].Amount
	}
	return t
}

func IsClosed() bool { return closed }

func IsSettled() bool { return settled }

// AllocOf is the pool money a project was awarded, valid after Settle.
func AllocOf(pid int) int64 {
	if pid < 0 || pid >= len(projects) {
		return 0
	}
	return alloc[pid]
}

// MatchOf is the project's raw match, as computed at Settle.
func MatchOf(pid int) int64 {
	if pid < 0 || pid >= len(projects) {
		return 0
	}
	return matched[pid]
}

// Awarded is the sum of allocations: equal to Pool() once settled with any
// matching weight, because the remainder is always handed out.
func Awarded() int64 {
	if !settled {
		return 0
	}
	return spent
}

// ---- view -----------------------------------------------------------------

func Render(path string) string {
	s := "# Matchwell\n\n"
	if label == "" {
		s += "No round yet.\n"
		return s
	}
	s += "Round `" + label + "`: a matching pool of " + strconv.FormatInt(pool, 10) +
		" split by quadratic funding. Each project matches as\n"
	s += "(Σ sqrt(contributor total))² − Σ contributor total, with integer square roots;\n"
	s += "the pool is then split by largest remainder so every unit is awarded.\n\n"
	if !settled {
		if closed {
			s += "* state: closed, awaiting settlement\n"
		} else {
			s += "* state: open for contributions\n"
		}
	} else {
		s += "* state: settled, " + strconv.FormatInt(spent, 10) + " of " +
			strconv.FormatInt(pool, 10) + " awarded\n"
	}
	s += "* projects: " + strconv.Itoa(len(projects)) + "\n\n"
	if len(projects) == 0 {
		return s
	}
	if path != "" {
		pid, err := strconv.Atoi(path)
		if err != nil || pid < 0 || pid >= len(projects) {
			s += "No project `" + path + "`.\n"
			return s
		}
		s += "## " + projects[pid].Name + "\n\n"
		s += "* contributors: " + strconv.Itoa(len(contrib[pid])) + "\n"
		s += "* contributed: " + strconv.FormatInt(TotalOf(pid), 10) + "\n"
		if settled {
			s += "* match (formula): " + strconv.FormatInt(matched[pid], 10) + "\n"
			s += "* awarded from the pool: " + strconv.FormatInt(alloc[pid], 10) + "\n"
		}
		if len(contrib[pid]) > 0 {
			s += "\n| contributor | total |\n| --- | --- |\n"
			for i := 0; i < len(contrib[pid]); i++ {
				s += "| " + short(contrib[pid][i].By) + " | " +
					strconv.FormatInt(contrib[pid][i].Amount, 10) + " |\n"
			}
		}
		return s
	}
	s += "| id | project | contributors | contributed | match | awarded |\n"
	s += "| --- | --- | --- | --- | --- | --- |\n"
	for pid := 0; pid < len(projects); pid++ {
		s += "| " + strconv.Itoa(pid) + " | " + projects[pid].Name + " | " +
			strconv.Itoa(len(contrib[pid])) + " | " + strconv.FormatInt(TotalOf(pid), 10) +
			" | " + strconv.FormatInt(matched[pid], 10) + " | " +
			strconv.FormatInt(alloc[pid], 10) + " |\n"
	}
	s += "\nContributions are aggregated per address before the square root: one address\n"
	s += "is one voice, whatever it splits its transfer into.\n"
	return s
}

func short(a string) string {
	if len(a) <= 12 {
		return a
	}
	return a[:6] + "…" + a[len(a)-4:]
}
