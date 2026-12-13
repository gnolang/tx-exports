package foulbrew_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	hr "gno.land/p/g1pz0jmxzathsvfgkykscuugcz3vjq7xg5s9p7rw/foulbrew/hiddenrole"
)

// Phases of a table. A table only moves forward.
type Phase int

const (
	Open      Phase = iota // seats filling
	Tickets                // anonymous tickets arriving
	Seeds                  // seats revealing their deal seeds
	Night                  // proofs: poison, protect, sleep
	Day                    // public votes
	Reveal                 // the seat that just died opens its ticket
	EndReveal              // game decided; every unrevealed seat opens its ticket
	Over                   // bonds paid out
	Cancelled              // never started or voided; bonds paid out
)

var phaseNames = []string{"open", "tickets", "seeds", "night", "day", "reveal", "end reveal", "over", "cancelled"}

func (p Phase) String() string { return phaseNames[p] }

const (
	Bond   int64 = 500_000 // 0.5 GNOT, refundable
	Skip         = 15      // vote for nobody
	MaxSay       = 140
)

// Phase lengths in blocks (onyx-1 makes a block about every 3 seconds).
type speed struct{ open, tickets, seeds, night, day, reveal, end int64 }

var (
	quick = speed{open: 28800, tickets: 60, seeds: 60, night: 60, day: 120, reveal: 40, end: 100}
	slow  = speed{open: 201600, tickets: 28800, seeds: 28800, night: 28800, day: 28800, reveal: 28800, end: 28800}
)

type Seat struct {
	Addr       address
	ID         []byte // 80-bit identity commitment
	SeedCommit []byte // sha256(seed secret)
	Seed       []byte // revealed seed secret
	Alive      bool
	Revealed   bool
	Slot       int // ticket slot, known after this seat reveals
	Vote       int // -1 not voted, Skip, or a seat index
	Said       string
	Paid       bool
}

type Table struct {
	ID       uint64
	Size     int
	Slow     bool
	Invite   []byte // sha256 of the invite code; nil for an open table
	Creator  address
	Phase    Phase
	Round    uint16
	Deadline int64

	Seats   []*Seat
	Tickets [][]byte // 80-bit ticket commitments, in arrival (slot) order
	Roles   []uint8  // role of each slot, public after the deal
	Seed    []byte

	used    map[string]bool // spent nullifiers
	proofs  int             // night proofs this night
	poison  int             // seat, -1 none
	protect int             // seat, -1 none
	pending int             // seat that must reveal, -1 none
	after   Phase           // where Reveal goes next
	Winner  string          // "gnomes", "spikers", or a reason for cancelling
	Log     []string
}

var (
	tables []*Table
	nextID uint64 = 1
)

func (t *Table) speed() speed {
	if t.Slow {
		return slow
	}
	return quick
}

func (t *Table) logf(s string) {
	t.Log = append(t.Log, "#"+strconv.FormatInt(runtime.ChainHeight(), 10)+" "+s)
}

func (t *Table) enter(p Phase, blocks int64) {
	t.Phase = p
	t.Deadline = runtime.ChainHeight() + blocks
	chain.Emit("Phase", "table", strconv.FormatUint(t.ID, 10), "phase", p.String(),
		"round", strconv.Itoa(int(t.Round)), "deadline", strconv.FormatInt(t.Deadline, 10))
}

func get(id uint64) *Table {
	if id == 0 || id >= nextID {
		panic("no such table")
	}
	return tables[id-1]
}

func (t *Table) seatOf(a address) int {
	for i, s := range t.Seats {
		if s.Addr == a {
			return i
		}
	}
	return -1
}

func (t *Table) alive() int {
	n := 0
	for _, s := range t.Seats {
		if s.Alive {
			n++
		}
	}
	return n
}

// ids returns the seat commitments; with livingOnly, dead seats are left empty.
func (t *Table) ids(livingOnly bool) [][]byte {
	out := make([][]byte, len(t.Seats))
	for i, s := range t.Seats {
		if !livingOnly || s.Alive {
			out[i] = s.ID
		}
	}
	return out
}

func (t *Table) spent(nullifier []byte) {
	k := hex.EncodeToString(nullifier)
	if t.used[k] {
		panic("this proof's nullifier was already used")
	}
	t.used[k] = true
}

// ---- Setting up a table ----

// NewTable opens a table of 5-8 seats. inviteHash is the hex sha256 of an invite code,
// or "" for a table anyone can join.
func NewTable(cur realm, size int, slowMode bool, inviteHash string) uint64 {
	hr.Counts(size) // panics outside 5-8
	t := &Table{ID: nextID, Size: size, Slow: slowMode, Creator: cur.Previous().Address(),
		used: map[string]bool{}, poison: -1, protect: -1, pending: -1}
	if inviteHash != "" {
		t.Invite = decodeHex(inviteHash, 32, "invite hash")
	}
	tables = append(tables, t)
	nextID++
	t.enter(Open, t.speed().open)
	t.logf("table opened")
	return t.ID
}

// Sit takes a seat with the bond (exactly Bond ugnot sent with the call).
// idCommit: 20 hex chars, the 80-bit Poseidon commitment of the player's identity secret.
// seedCommit: 64 hex chars, sha256 of a random seed secret revealed after the tickets.
func Sit(cur realm, id uint64, idCommit, seedCommit, invite string) {
	// The bond arrives as the origin send, so only a direct user call may sit: a `maketx run`
	// script could otherwise spend the send before calling here (Gno security guide).
	if !cur.Previous().IsUserCall() {
		panic("sit with a direct call")
	}
	t := get(id)
	if t.Phase != Open {
		panic("this table is not taking seats")
	}
	if t.Invite != nil {
		h := sha256.Sum256([]byte(invite))
		if hex.EncodeToString(h[:]) != hex.EncodeToString(t.Invite) {
			panic("wrong invite code")
		}
	}
	caller := cur.Previous().Address()
	if t.seatOf(caller) >= 0 {
		panic("one seat per address")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf("ugnot") != Bond {
		panic("send exactly " + strconv.FormatInt(Bond, 10) + "ugnot as the bond")
	}
	idc := decodeHex(idCommit, 10, "identity commitment")
	if string(idc) == string(make([]byte, 10)) {
		panic("empty identity commitment")
	}
	// Compare bytes, not text: the hex decoder takes either case.
	for _, s := range t.Seats {
		if string(s.ID) == string(idc) {
			panic("identity commitment already seated")
		}
	}
	t.Seats = append(t.Seats, &Seat{Addr: caller, ID: idc, SeedCommit: decodeHex(seedCommit, 32, "seed commitment"),
		Alive: true, Slot: -1, Vote: -1})
	t.logf("seat " + strconv.Itoa(len(t.Seats)-1) + " taken")
	if len(t.Seats) == t.Size {
		t.enter(Tickets, t.speed().tickets)
		t.logf("table full; tickets open")
	}
}

// Leave gives up a seat (and gets the bond back) while the table is still filling.
func Leave(cur realm, id uint64) {
	t := get(id)
	i := t.seatOf(cur.Previous().Address())
	if t.Phase != Open || i < 0 {
		panic("nothing to leave")
	}
	s := t.Seats[i]
	t.Seats = append(t.Seats[:i], t.Seats[i+1:]...)
	newPayer(banker.NewBanker(banker.BankerTypeRealmSend, cur), cur.Address()).pay(s.Addr, Bond)
	t.logf("a seat was given up")
}

// ---- The deal ----

// Ticket accepts an anonymous ticket. Anyone may send it (a relayer or a fresh burner);
// the proof shows it belongs to one of the seats without saying which.
func Ticket(cur realm, id uint64, nullifier, commit, proof string) {
	t := get(id)
	if t.Phase != Tickets {
		panic("not taking tickets")
	}
	n := decodeHex(nullifier, 32, "nullifier")
	c := checkTicket(t.ID, t.ids(false), n, commit, proof)
	t.spent(n)
	for _, k := range t.Tickets {
		if string(k) == string(c) {
			panic("duplicate ticket")
		}
	}
	t.Tickets = append(t.Tickets, c)
	t.logf("ticket " + strconv.Itoa(len(t.Tickets)) + " of " + strconv.Itoa(t.Size))
	if len(t.Tickets) == t.Size {
		t.enter(Seeds, t.speed().seeds)
		t.logf("all tickets in; seats reveal their seeds")
	}
}

// RevealSeed opens the seat's seed commitment. When every seat has, the roles are dealt.
func RevealSeed(cur realm, id uint64, seed string) {
	t := get(id)
	i := t.seatOf(cur.Previous().Address())
	if t.Phase != Seeds || i < 0 {
		panic("no seed to reveal")
	}
	s := t.Seats[i]
	if s.Seed != nil {
		panic("seed already revealed")
	}
	b, err := hex.DecodeString(seed)
	if err != nil || len(b) == 0 || len(b) > 64 {
		panic("bad seed")
	}
	h := sha256.Sum256(b)
	if hex.EncodeToString(h[:]) != hex.EncodeToString(s.SeedCommit) {
		panic("seed does not match its commitment")
	}
	s.Seed = b
	for _, x := range t.Seats {
		if x.Seed == nil {
			return
		}
	}
	seeds := make([][]byte, len(t.Seats))
	for k, x := range t.Seats {
		seeds[k] = x.Seed
	}
	t.Seed = hr.Seed(t.ID, seeds, t.Tickets)
	t.Roles = hr.Deal(t.Size, t.Seed)
	t.logf("roles dealt")
	t.startNight()
}

// ---- Nights ----

func (t *Table) startNight() {
	t.Round++
	t.proofs, t.poison, t.protect = 0, -1, -1
	t.enter(Night, t.speed().night)
	t.logf("night " + strconv.Itoa(int(t.Round)) + " falls")
}

// Night accepts one night proof per living seat: a poison, a protect or a sleep. The move and
// its target are public; the proof shows only that some living seat holding that card made it.
// Sent by a relayer or a burner; the realm never learns which seat sent which move.
// With two Spikers, the first poison of the night counts.
func NightMove(cur realm, id uint64, nullifier string, action int, proof string) {
	t := get(id)
	if t.Phase != Night {
		panic("it is not night")
	}
	if action < 0 || action > 255 {
		panic("bad action")
	}
	n := decodeHex(nullifier, 32, "nullifier")
	checkMove(t.ID, t.Round, hr.ModeNight, t.Roles, t.ids(true), t.Tickets, n, uint64(action), proof)
	t.spent(n)
	kind, target := hr.NightAction(uint64(action))
	if target < t.Size && t.Seats[target].Alive {
		if kind == hr.Spiker && t.poison < 0 {
			t.poison = target
		}
		if kind == hr.Herbalist && t.protect < 0 {
			t.protect = target
		}
	}
	t.proofs++
	t.logf("a night proof arrived (" + strconv.Itoa(t.proofs) + " of " + strconv.Itoa(t.alive()) + ")")
	if t.proofs == t.alive() {
		t.dawn()
	}
}

func (t *Table) dawn() {
	if t.poison >= 0 && t.poison != t.protect {
		t.kill(t.poison, "dawn: mug "+strconv.Itoa(t.poison)+" was spiked", Day)
		return
	}
	if t.poison >= 0 {
		t.logf("dawn: mug " + strconv.Itoa(t.poison) + " was spiked, but the Herbalist saved it")
	} else {
		t.logf("dawn: every mug is clean")
	}
	t.startDay()
}

// ---- Days ----

func (t *Table) startDay() {
	for _, s := range t.Seats {
		s.Vote, s.Said = -1, ""
	}
	t.enter(Day, t.speed().day)
	t.logf("day " + strconv.Itoa(int(t.Round)))
}

// Vote names a living seat to throw out, or Skip (15). Votes can change until everyone
// has voted or the day ends.
func Vote(cur realm, id uint64, target int) {
	t := get(id)
	i := t.seatOf(cur.Previous().Address())
	if t.Phase != Day || i < 0 || !t.Seats[i].Alive {
		panic("no vote to cast")
	}
	if target != Skip && (target < 0 || target >= t.Size || !t.Seats[target].Alive) {
		panic("vote for a living seat or 15 to skip")
	}
	t.Seats[i].Vote = target
	chain.Emit("Vote", "table", strconv.FormatUint(t.ID, 10), "seat", strconv.Itoa(i), "target", strconv.Itoa(target))
	for _, s := range t.Seats {
		if s.Alive && s.Vote < 0 {
			return
		}
	}
	t.resolveDay()
}

// Say posts one line of table talk for the day: the seat's latest line, cleared at the next day.
// The line is public and signed by the seat's own address, so nobody can speak for another seat.
func Say(cur realm, id uint64, text string) {
	t := get(id)
	i := t.seatOf(cur.Previous().Address())
	if t.Phase != Day || i < 0 || !t.Seats[i].Alive {
		panic("nothing to say here")
	}
	if len(text) == 0 || len(text) > MaxSay || strings.ContainsAny(text, "\n\r") {
		panic("one line, up to 140 characters")
	}
	t.Seats[i].Said = text
}

func (t *Table) resolveDay() {
	count := map[int]int{}
	for _, s := range t.Seats {
		if s.Alive && s.Vote >= 0 {
			count[s.Vote]++
		}
	}
	best, top, tie := -1, 0, false
	for k := 0; k <= Skip; k++ {
		c := count[k]
		if c > top {
			best, top, tie = k, c, false
		} else if c == top && c > 0 {
			tie = true
		}
	}
	if best >= 0 && best != Skip && !tie {
		t.kill(best, "the table threw out mug "+strconv.Itoa(best), Night)
		return
	}
	t.logf("no one was thrown out")
	t.startNight()
}

// ---- Deaths, reveals and the end ----

func (t *Table) kill(seat int, why string, next Phase) {
	t.Seats[seat].Alive = false
	t.pending, t.after = seat, next
	t.logf(why)
	t.enter(Reveal, t.speed().reveal)
}

// RevealRole opens a seat's ticket with a reveal proof (seat and slot). In the Reveal phase
// only the seat that just died may reveal; at the end, every unrevealed seat does.
func RevealRole(cur realm, id uint64, nullifier string, action int, proof string) {
	t := get(id)
	if t.Phase != Reveal && t.Phase != EndReveal {
		panic("nothing to reveal now")
	}
	if action < 0 || action > 255 {
		panic("bad action")
	}
	n := decodeHex(nullifier, 32, "nullifier")
	checkMove(t.ID, 0, hr.ModeReveal, t.Roles, t.ids(false), t.Tickets, n, uint64(action), proof)
	seat, slot := hr.RevealAction(uint64(action))
	if seat >= t.Size || slot >= t.Size || t.Seats[seat].Revealed {
		panic("bad reveal")
	}
	if t.Phase == Reveal && seat != t.pending {
		panic("only the fallen seat reveals now")
	}
	t.spent(n)
	s := t.Seats[seat]
	s.Revealed, s.Slot = true, slot
	t.logf("mug " + strconv.Itoa(seat) + " was " + roleName(t.Roles[slot]))
	if t.Phase == EndReveal {
		for _, x := range t.Seats {
			if !x.Revealed {
				return
			}
		}
		t.finish(newPayer(banker.NewBanker(banker.BankerTypeRealmSend, cur), cur.Address()))
		return
	}
	t.pending = -1
	if t.decided() {
		return
	}
	if t.after == Day {
		t.startDay()
	} else {
		t.startNight()
	}
}

func roleName(r uint8) string {
	switch r {
	case hr.Spiker:
		return "a Spiker"
	case hr.Herbalist:
		return "the Herbalist"
	}
	return "a Gnome"
}

// decided checks the win rule. Every dead seat has revealed by now, so the count is exact.
func (t *Table) decided() bool {
	spikers, _ := hr.Counts(t.Size)
	for _, s := range t.Seats {
		if !s.Alive && s.Revealed && t.Roles[s.Slot] == hr.Spiker {
			spikers--
		}
	}
	others := t.alive() - spikers
	switch {
	case spikers == 0:
		t.Winner = "gnomes"
	case spikers >= others:
		t.Winner = "spikers"
	default:
		return false
	}
	t.logf("the " + t.Winner + " win; everyone reveals")
	t.enter(EndReveal, t.speed().end)
	return true
}

// ClosePhase moves a table on once its deadline has passed. Anyone may call it, so no
// player or relayer can stall a game.
func ClosePhase(cur realm, id uint64) {
	t := get(id)
	if runtime.ChainHeight() <= t.Deadline {
		panic("the phase is still running")
	}
	pp := newPayer(banker.NewBanker(banker.BankerTypeRealmSend, cur), cur.Address())
	switch t.Phase {
	case Open:
		t.cancel(pp, "the table never filled", nil)
	case Tickets:
		// Tickets are anonymous, so nobody can be blamed: everyone gets the bond back.
		t.cancel(pp, "not every ticket arrived", nil)
	case Seeds:
		t.cancel(pp, "a seat kept its seed", func(s *Seat) bool { return s.Seed == nil })
	case Night:
		t.logf("night ended with " + strconv.Itoa(t.proofs) + " of " + strconv.Itoa(t.alive()) + " proofs")
		t.dawn()
	case Day:
		t.resolveDay()
	case Reveal:
		p := t.pending
		t.cancel(pp, "mug "+strconv.Itoa(p)+" would not reveal", func(s *Seat) bool { return s == t.Seats[p] })
	case EndReveal:
		t.finish(pp)
	default:
		panic("this table is finished")
	}
}

// cancel ends a table. Seats matching guilty lose their bond to the others.
func (t *Table) cancel(p payer, why string, guilty func(*Seat) bool) {
	t.Winner = "cancelled: " + why
	t.logf(t.Winner)
	t.settle(p, guilty)
	t.Phase = Cancelled
}

// finish pays out a decided game: seats that never revealed lose their bond to those who did.
func (t *Table) finish(p payer) {
	t.settle(p, func(s *Seat) bool { return !s.Revealed })
	t.Phase = Over
	t.logf("bonds returned")
	chain.Emit("GameOver", "table", strconv.FormatUint(t.ID, 10), "winner", t.Winner)
}

func (t *Table) settle(p payer, guilty func(*Seat) bool) {
	var good []*Seat
	slashed := int64(0)
	for _, s := range t.Seats {
		if guilty != nil && guilty(s) {
			slashed += Bond
		} else {
			good = append(good, s)
		}
	}
	if len(good) == 0 {
		return // nobody to pay; the bonds stay in the realm
	}
	share := slashed / int64(len(good))
	for _, s := range good {
		p.pay(s.Addr, Bond+share)
		s.Paid = true
	}
}

// payer sends bonds out of the realm. Built inside each public function from its realm.
type payer struct {
	bk   banker.Banker
	from address
}

func newPayer(bk banker.Banker, from address) payer { return payer{bk, from} }

func (p payer) pay(to address, amount int64) {
	if amount > 0 {
		p.bk.SendCoins(p.from, to, chain.Coins{{"ugnot", amount}})
	}
}
