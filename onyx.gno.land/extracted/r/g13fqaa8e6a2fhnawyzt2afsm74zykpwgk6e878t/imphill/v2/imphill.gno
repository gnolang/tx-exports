// Package imphill is a King-of-the-Hill for nano Core War warriors.
//
// Every battle is run on-chain by the Redcode interpreter in the redcode
// pure package imported below. Submit a warrior of up to 5 instructions; it fights
// every warrior on the hill Rounds times inside the same transaction, scores
// are updated (win 3, tie 1) and the lowest warrior falls off.
package imphill

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g13fqaa8e6a2fhnawyzt2afsm74zykpwgk6e878t/redcode"
	"gno.land/p/nt/avl/v0"
)

const (
	// HillSize is how many warriors stay on the hill. It is bounded by the
	// gas of one Submit: HillSize * Rounds battles per transaction.
	HillSize = 4
	// Rounds per pairing. With one round the first mover is taken from the
	// same hash as the position; with two, each side moves first once.
	Rounds = 1
	// MaxNameLen bounds warrior names.
	MaxNameLen = 32
)

// Warrior is one submitted program.
type Warrior struct {
	ID     int
	Name   string
	Author string
	Owner  address
	Code   []redcode.Insn
	Start  int
	Height int64
	OnHill bool
	Age    int // challenges survived while on the hill
	FellAt int // challenge id that pushed it off, 0 if never on or still on
}

// Match is one round between a challenger (loaded at 0) and a defender.
type Match struct {
	ID         int
	Challenger int
	Defender   int
	Pos        int // load address of the defender
	First      int // 0: challenger moves first, 1: defender moves first
	Winner     int // 0 challenger, 1 defender, -1 tie
	Cycles     int
}

// Challenge records what one Submit did.
type Challenge struct {
	ID      int // equals the challenger's warrior id
	Before  []int
	After   []int
	Matches []int
	Dropped int // warrior id that fell off, 0 if the hill was not full
}

type pair struct{ lowWins, highWins, ties int }

var (
	admin      address
	warriors   = avl.NewTree() // key(id) -> *Warrior
	matches    = avl.NewTree() // key(id) -> *Match
	challenges = avl.NewTree() // key(id) -> *Challenge
	pairs      = avl.NewTree() // "low-high" -> *pair
	submitters = avl.NewTree() // address -> number of submits
	labels     = avl.NewTree() // address -> "team" or "agent: <name>"
	hill       []int
	nextID     = 1
	nextMatch  = 1

	// Wallet counts for the usage line, kept up to date by Submit and
	// Label so the home page never walks all submitters.
	outsideWallets int
	teamWallets    int

	// realmPath is this realm's path without the chain domain, for
	// example "/r/<namespace>/imphill". Every gnoweb link is built from
	// it, so the links follow the namespace the realm is deployed under.
	realmPath string
)

func init() {
	admin = unsafe.OriginCaller()
	realmPath = unsafe.CurrentRealm().PkgPath()
	if i := strings.IndexByte(realmPath, '/'); i > 0 {
		realmPath = realmPath[i:]
	}
}

func key(id int) string {
	s := itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getWarrior(id int) *Warrior {
	v := warriors.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Warrior)
}

func getMatch(id int) *Match {
	v := matches.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Match)
}

func pairKey(a, b int) (string, bool) {
	if a < b {
		return key(a) + "-" + key(b), true
	}
	return key(b) + "-" + key(a), false
}

// placement derives the defender position and first mover for round r
// from the two warrior ids only. The challenger's code is not an input, so
// editing a warrior (even an instruction that never runs) cannot move it to
// a better spot: only what the code does changes the result. It does not
// use the block height either, so a dry run (gas estimate), Preview and
// Submit fight the same rounds as long as no other warrior is submitted in
// between.
func placement(challenger, defender, r int) (pos, first int) {
	x := uint64(challenger)*7919 + uint64(defender)*104729 + uint64(r)*15485863 + 1
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	span := uint64(redcode.CoreSize - 2*redcode.MinDistance + 1)
	return redcode.MinDistance + int(x%span), int((x>>8)%2+uint64(r)) % 2
}

// cleanName keeps letters, digits, space and _ . - so names are safe to
// print in markdown without escaping.
func cleanName(s string) string {
	s = strings.TrimSpace(s)
	var b strings.Builder
	for i := 0; i < len(s) && b.Len() < MaxNameLen; i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '_' || c == '.' || c == '-' {
			b.WriteByte(c)
		}
	}
	return strings.TrimSpace(b.String())
}

func toWarrior(w *Warrior) *redcode.Warrior {
	return &redcode.Warrior{Name: w.Name, Author: w.Author, Code: w.Code, Start: w.Start}
}

// Submit assembles source and sends it up the hill. name overrides the
// ;name line when not empty. It returns the new warrior id.
func Submit(cur realm, name, source string) int {
	return submit(cur.Previous().Address(), name, source)
}

// SubmitChecked is Submit for a warrior that was previewed: challenge is
// the warrior id the preview page showed (see Preview). If another warrior
// was submitted since, the hill the preview fought has changed, so the
// transaction fails instead of fighting rounds nobody looked at.
func SubmitChecked(cur realm, name, source string, challenge int) int {
	if challenge != nextID {
		panic("the hill changed since your preview (you previewed challenge " + itoa(challenge) + ", the next is " + itoa(nextID) + "): preview again")
	}
	return submit(cur.Previous().Address(), name, source)
}

func submit(caller address, name, source string) int {
	prog, err := redcode.Parse(source)
	if err != nil {
		panic("redcode: " + err.Error())
	}
	n := cleanName(name)
	if n == "" {
		n = cleanName(prog.Name)
	}
	if n == "" {
		n = "warrior " + itoa(nextID)
	}
	height := runtime.ChainHeight()
	w := &Warrior{
		ID: nextID, Name: n, Author: cleanName(prog.Author), Owner: caller,
		Code: prog.Code, Start: prog.Start, Height: height,
	}
	nextID++
	warriors.Set(key(w.ID), w)

	ch := &Challenge{ID: w.ID, Before: append([]int{}, hill...)}
	cw := toWarrior(w)
	for _, did := range hill {
		d := getWarrior(did)
		dw := toWarrior(d)
		pk, low := pairKey(w.ID, did)
		p := &pair{}
		for r := 0; r < Rounds; r++ {
			pos, first := placement(w.ID, did, r)
			res, _ := redcode.Battle(cw, dw, pos, first, 0)
			m := &Match{ID: nextMatch, Challenger: w.ID, Defender: did, Pos: pos, First: first, Winner: res.Winner, Cycles: res.Cycles}
			nextMatch++
			matches.Set(key(m.ID), m)
			ch.Matches = append(ch.Matches, m.ID)
			switch {
			case res.Winner == -1:
				p.ties++
			case (res.Winner == 0) == low:
				p.lowWins++
			default:
				p.highWins++
			}
		}
		pairs.Set(pk, p)
	}

	hill = append(hill, w.ID)
	w.OnHill = true
	if len(hill) > HillSize {
		worst := lowestIndex(hill, score)
		out := getWarrior(hill[worst])
		out.OnHill = false
		out.FellAt = w.ID
		ch.Dropped = out.ID
		kept := make([]int, 0, HillSize)
		for i, id := range hill {
			if i != worst {
				kept = append(kept, id)
			}
		}
		hill = kept
	}
	for _, id := range hill {
		if id != w.ID {
			getWarrior(id).Age++
		}
	}
	sortHill()
	ch.After = append([]int{}, hill...)
	challenges.Set(key(ch.ID), ch)

	cnt := 0
	if v := submitters.Get(caller.String()); v != nil {
		cnt = v.(int)
	} else if labels.Has(caller.String()) {
		teamWallets++
	} else {
		outsideWallets++
	}
	submitters.Set(caller.String(), cnt+1)
	chain.Emit("Challenge", "warrior", itoa(w.ID), "owner", caller.String(), "onHill", boolStr(w.OnHill), "dropped", itoa(ch.Dropped))
	return w.ID
}

// lowestIndex returns the index in ids of the warrior that falls off a
// full hill: the lowest score, and on a tie the newest (highest id). Submit
// and Preview both use it, so Preview names the same warrior Submit drops.
func lowestIndex(ids []int, scoreOf func(int) int) int {
	worst, worstScore := -1, 0
	for i, id := range ids {
		s := scoreOf(id)
		if worst < 0 || s < worstScore || (s == worstScore && id > ids[worst]) {
			worst, worstScore = i, s
		}
	}
	return worst
}

// score is the current hill score of id against the other hill members.
func score(id int) int {
	s := 0
	for _, other := range hill {
		if other == id {
			continue
		}
		w, _, t := record(id, other)
		s += 3*w + t
	}
	return s
}

// record returns wins, losses and ties of a against b.
func record(a, b int) (int, int, int) {
	pk, low := pairKey(a, b)
	v := pairs.Get(pk)
	if v == nil {
		return 0, 0, 0
	}
	p := v.(*pair)
	if low {
		return p.lowWins, p.highWins, p.ties
	}
	return p.highWins, p.lowWins, p.ties
}

func sortHill() {
	for i := 1; i < len(hill); i++ {
		for j := i; j > 0; j-- {
			a, b := hill[j-1], hill[j]
			sa, sb := score(a), score(b)
			if sb > sa || (sb == sa && b < a) {
				hill[j-1], hill[j] = b, a
			}
		}
	}
}

// previewRound is one round Preview would fight.
type previewRound struct {
	Defender int
	Pos      int
	First    int
	Winner   int
	Cycles   int
}

// previewRounds runs prog against the current hill exactly as Submit
// would, without saving anything, and returns the rounds and the score.
func previewRounds(prog *redcode.Warrior) ([]previewRound, int) {
	var out []previewRound
	total := 0
	for _, did := range hill {
		d := getWarrior(did)
		for r := 0; r < Rounds; r++ {
			pos, first := placement(nextID, did, r)
			res, _ := redcode.Battle(prog, toWarrior(d), pos, first, 0)
			out = append(out, previewRound{Defender: did, Pos: pos, First: first, Winner: res.Winner, Cycles: res.Cycles})
			switch res.Winner {
			case 0:
				total += 3
			case -1:
				total++
			}
		}
	}
	return out, total
}

// projection is what a Submit of the previewed warrior would do to the
// hill right now. IDs is the hill plus the newcomer (id nextID, last).
// Dropped is the warrior that would fall off, 0 while the hill is not full.
// Scores holds each score after the Submit; a score only counts results
// against warriors still on the hill, so for the dropped warrior it is the
// score it fell with.
type projection struct {
	IDs     []int
	Scores  map[int]int
	Dropped int
}

// project applies the preview rounds to the current scores with the same
// drop rule as Submit.
func project(rounds []previewRound, total int) projection {
	ids := append(append([]int{}, hill...), nextID)
	vsNew := map[int]int{} // a defender's points against the newcomer
	newVs := map[int]int{} // the newcomer's points against a defender
	for _, r := range rounds {
		switch r.Winner {
		case 0:
			newVs[r.Defender] += 3
		case 1:
			vsNew[r.Defender] += 3
		default:
			newVs[r.Defender]++
			vsNew[r.Defender]++
		}
	}
	scores := map[int]int{nextID: total}
	for _, id := range hill {
		scores[id] = score(id) + vsNew[id]
	}
	p := projection{IDs: ids, Scores: scores}
	if len(ids) <= HillSize {
		return p
	}
	p.Dropped = ids[lowestIndex(ids, func(id int) int { return scores[id] })]
	after := map[int]int{p.Dropped: scores[p.Dropped]}
	for _, id := range ids {
		switch {
		case id == p.Dropped:
		case p.Dropped == nextID:
			after[id] = scores[id] - vsNew[id]
		case id == nextID:
			after[id] = scores[id] - newVs[p.Dropped]
		default:
			w, _, t := record(id, p.Dropped)
			after[id] = scores[id] - 3*w - t
		}
	}
	p.Scores = after
	return p
}

// rank is the newcomer's place on the hill after the Submit (1 = top), or
// 0 if it would fall off. Ties rank the older warrior higher, as sortHill.
func (p projection) rank() int {
	if p.Dropped == nextID {
		return 0
	}
	r := 1
	for _, id := range p.IDs {
		if id != nextID && id != p.Dropped && p.Scores[id] >= p.Scores[nextID] {
			r++
		}
	}
	return r
}

// Preview runs source against the current hill without saving anything and
// returns one line per round plus the score it would get. It is read-only:
// call it with gno_eval / vm/qeval, or open the ":preview" page in gnoweb.
func Preview(source string) string {
	prog, err := redcode.Parse(source)
	if err != nil {
		return "error: " + err.Error()
	}
	rounds, total := previewRounds(prog)
	var b strings.Builder
	for _, r := range rounds {
		b.WriteString("vs #" + itoa(r.Defender) + " " + getWarrior(r.Defender).Name + " pos " + itoa(r.Pos) + ": " + outcome(r.Winner) + " at cycle " + itoa(r.Cycles) + "\n")
	}
	b.WriteString("score " + itoa(total) + " (a Submit gets the same result unless another warrior is submitted first)\n")
	b.WriteString("challenge " + itoa(nextID) + " (pass it to SubmitChecked to fail instead of fighting a changed hill)\n")
	p := project(rounds, total)
	if k := p.rank(); k > 0 {
		b.WriteString("a Submit now would place it at rank " + itoa(k) + " of " + itoa(len(p.IDs)-boolInt(p.Dropped != 0)) + "\n")
	} else {
		b.WriteString("a Submit now would not make the hill: it would fall off straight away\n")
	}
	if p.Dropped != 0 && p.Dropped != nextID {
		b.WriteString("falls off: #" + itoa(p.Dropped) + " " + getWarrior(p.Dropped).Name + "\n")
	}
	return b.String()
}

// Duel runs one round between two sources at a chosen position, read-only.
func Duel(a, b string, pos, first int) string {
	pa, err := redcode.Parse(a)
	if err != nil {
		return "error in A: " + err.Error()
	}
	pb, err := redcode.Parse(b)
	if err != nil {
		return "error in B: " + err.Error()
	}
	if pos < redcode.MinDistance || pos > redcode.CoreSize-redcode.MinDistance || (first != 0 && first != 1) {
		return "error: pos must be 5..75 and first 0 or 1"
	}
	res, _ := redcode.Battle(pa, pb, pos, first, 0)
	return "A " + outcome(res.Winner) + " at cycle " + itoa(res.Cycles)
}

// SetCost replaces the cost shown before a Submit that fights n rounds:
// the storage deposit in ugnot, measured with a real Submit on this chain,
// and the worst gas used in millions. Only the deployer may call it; it changes the
// text on the preview and submit pages, nothing else.
func SetCost(cur realm, n, depositUgnot, worstGasMillion int) {
	if cur.Previous().Address() != admin {
		panic("only the deployer can set costs")
	}
	if n < 0 || n >= len(depositByRounds) || depositUgnot <= 0 || worstGasMillion <= 0 {
		panic("bad cost row")
	}
	depositByRounds[n] = depositUgnot
	worstGas[n] = worstGasMillion
	costOnChain[n] = true
}

// Label marks an address as a team or agent wallet so usage stats can leave
// it out. Only the deployer may call it.
func Label(cur realm, addr address, label string) {
	if cur.Previous().Address() != admin {
		panic("only the deployer can label wallets")
	}
	k := addr.String()
	l := cleanName(label)
	was := labels.Has(k)
	if l == "" {
		labels.Remove(k)
	} else {
		labels.Set(k, l)
	}
	if submitters.Has(k) && was != (l != "") {
		if was {
			teamWallets--
			outsideWallets++
		} else {
			teamWallets++
			outsideWallets--
		}
	}
}

// roundsOf returns up to limit rounds fought by warrior id, newest first,
// without walking the whole match history. A warrior fights once per
// challenge while it is on the hill: in its own challenge as the
// challenger, then once in every later challenge until it falls off. So
// the rounds are found in challenges id .. last, at most HillSize*Rounds
// lookups each.
func roundsOf(id, limit int) []*Match {
	w := getWarrior(id)
	if w == nil {
		return nil
	}
	last := nextID - 1
	if !w.OnHill && w.FellAt != 0 {
		last = w.FellAt
	}
	var out []*Match
	for cid := last; cid >= id && len(out) < limit; cid-- {
		v := challenges.Get(key(cid))
		if v == nil {
			continue
		}
		ch := v.(*Challenge)
		for i := len(ch.Matches) - 1; i >= 0 && len(out) < limit; i-- {
			m := getMatch(ch.Matches[i])
			if m.Challenger == id || m.Defender == id {
				out = append(out, m)
			}
		}
	}
	return out
}

func outcome(winner int) string {
	switch winner {
	case 0:
		return "wins"
	case 1:
		return "loses"
	}
	return "ties"
}

func boolStr(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func boolInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var b [20]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		b[i] = '-'
	}
	return string(b[i:])
}

func atoi(s string) (int, bool) {
	if s == "" || len(s) > 9 {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int(s[i]-'0')
	}
	return n, true
}
