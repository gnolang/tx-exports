// Package sandiwara is a sealed-envelope social deduction game.
//
// The roles are sealed before the first night, and the dealer cannot rewrite
// them after the last.
//
// # What this realm does, and what it does not do
//
// Gno.land state is public. A contract cannot hold a secret. This realm
// therefore does NOT implement an autonomous referee that secretly knows who
// the werewolf is: without MPC or zero-knowledge proofs there is nowhere to
// put such a secret, and claiming otherwise would be a lie.
//
// What it does implement is a dealer commitment. Before play starts the dealer
// publishes a Merkle root over one envelope per seat, where envelope i is
// acak.Commit(salt_i, []byte(role_i)) = sha256(salt_i || role_i). The root is
// public; the roles are not. At the end the dealer must open every envelope and
// the realm recomputes the tree itself. So the role map provably could not have
// changed after the game began.
//
// Night actions and votes are committed during play and revealed when their
// phase closes, so the action log is equally non-rewritable.
//
// Secrecy DURING play depends on the dealer not leaking. Verifiability AFTER
// play is total.
//
// # Phases
//
//	LOBBY -> SEAL -> NIGHT -> DAWN -> VOTE -> REVEAL -> DONE
//
// See docs/ARCHITECTURE.md for the phase table: who may call what, when.
package sandiwara

import (
	"chain"
	"chain/runtime"

	"gno.land/p/g1xf93j69vmuav53rlshfd249yyehq9jedrkwteq/acak"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Phase is a stage of the game. The integer values are part of the public
// transcript, so they are fixed here and never reordered.
type Phase int

const (
	PhaseLobby  Phase = iota // players join
	PhaseSeal                // dealer publishes the role root
	PhaseNight               // night actions committed, then revealed
	PhaseDawn                // night resolved, outcome public
	PhaseVote                // elimination votes committed, then revealed
	PhaseReveal              // dealer opens every role envelope
	PhaseDone                // transcript is final
)

// phaseNames maps a phase to the word used in the UI and the transcript.
var phaseNames = [...]string{
	PhaseLobby:  "LOBBY",
	PhaseSeal:   "SEAL",
	PhaseNight:  "NIGHT",
	PhaseDawn:   "DAWN",
	PhaseVote:   "VOTE",
	PhaseReveal: "REVEAL",
	PhaseDone:   "DONE",
}

func (p Phase) String() string {
	if p < 0 || int(p) >= len(phaseNames) {
		return "UNKNOWN"
	}
	return phaseNames[p]
}

// AcceptsSeatActions reports whether p has work a seat can do: a night action in
// NIGHT, a vote in DAWN or VOTE.
//
// The other phases are waiting on the dealer (SEAL, REVEAL) or on the lobby to
// fill (LOBBY), or are over (DONE). No seat owes anything there, which is why the
// board draws no waiting halo for any of them.
func (p Phase) AcceptsSeatActions() bool {
	switch p {
	case PhaseNight, PhaseDawn, PhaseVote:
		return true
	}
	return false
}

// Limits on table size. The brief fixes these; they are also what keeps the
// SVG seat map legible.
const (
	MinPlayersFloor = 5
	MaxPlayersCeil  = 12

	// SaltSize is the envelope salt length. It matches acak.Commit, which
	// refuses anything but 32 bytes: a shorter salt would let an observer
	// brute-force an envelope's role before the dealer reveals it.
	SaltSize = 32

	// HashSize is the length of every commitment and of the role root.
	HashSize = 32

	// StakeAmount is the refundable deposit a seat posts to join, in
	// StakeDenom. It is a deposit, not a wager: see docs/ARCHITECTURE.md.
	StakeAmount int64 = 100000

	// StakeDenom is the only denom a seat may pay its stake in.
	StakeDenom = "ugnot"

	// UnrevealedAction is the marker stored for a player who committed and
	// then refused to reveal, or who let the phase deadline pass. Their
	// commitment stays on record; their action does not resolve.
	UnrevealedAction = "UNREVEALED"

	// EventDealerDisputed is the permanent, indexed record that the dealer's
	// reveal did not match the root sealed before play. This is the single
	// most important event this realm emits.
	EventDealerDisputed = "DealerDisputed"

	// DefaultPageSize is how many rows a paged read returns when the caller
	// does not ask for a size. Both ledgers this realm exposes — tables and
	// EXP — are append-only, so an unpaged read would grow without bound and
	// every visitor's poll would pay for every table ever opened.
	DefaultPageSize = 50

	// MaxPageSize is the ceiling a caller can ask for. It is a clamp, not a
	// rejection: a client that asks for more than this gets a valid page, so
	// a stale or optimistic client degrades instead of failing.
	MaxPageSize = 200
)

// Seat is one player at the table.
//
// Note what is NOT here: no role. Roles never enter realm state before the
// dealer's reveal, because state is public and storing them would leak them.
type Seat struct {
	Addr     address
	JoinedAt int64

	// Night commitment and reveal.
	NightCommit []byte
	NightAction string
	NightSalt   []byte
	NightOpen   bool // revealed and verified

	// Vote commitment and reveal.
	VoteCommit []byte
	VoteTarget string
	VoteSalt   []byte
	VoteOpen   bool

	Alive bool

	// Absent records that this seat let a phase deadline pass without acting.
	// It is public, and it is the whole penalty: a stall does not block the
	// table, it only writes this seat's name into the transcript.
	Absent bool

	// Stake is the deposit this seat posted at join, in StakeDenom. It is
	// written from the transaction's send envelope, never from an argument,
	// so a refund can never exceed what was actually paid in.
	Stake int64

	// StakeSettled records that this seat's stake has already been returned
	// or forfeited. It is the guard that makes settlement idempotent: without
	// it, a second settlement pass would pay every seat twice.
	StakeSettled bool

	// StakeForfeited records that the stake was kept by the realm, which
	// happens only when the seat was Absent.
	StakeForfeited bool

	// EXPEarned is what this seat scored for this game, written once at the
	// transition into DONE so the page can show the receipt without
	// recomputing it.
	EXPEarned int
}

// HasActed reports whether this seat has done the work phase p asks of it: a
// night commitment in NIGHT, a vote commitment in DAWN and VOTE.
//
// This is the one place the question "has this seat acted?" is answered. Every
// caller — the phase machine, the progress banner, the chips — asks here, so a
// seat cannot be "waiting" to one reader and "done" to another.
//
// It reads the record and nothing else: a seat that committed did act, even if
// it is no longer alive. Whether the seat is still at the table is a separate
// fact, and OwesAction is the one place the two are combined. Keeping Alive out
// of here is deliberate — the bug this replaced was Alive being special-cased in
// two places that then disagreed.
//
// It is total: a phase where a seat has nothing to do is not a question with a
// false answer, it is not a question at all, and this returns false rather than
// panicking.
func (s *Seat) HasActed(p Phase) bool {
	switch p {
	case PhaseNight:
		return len(s.NightCommit) != 0
	case PhaseDawn, PhaseVote:
		return len(s.VoteCommit) != 0
	case PhaseReveal, PhaseDone:
		// After voting closes, the vote reveal is the record of what this seat
		// did. It is the existing contract and it is what the board has always
		// shown; DONE keeps it so a finished table still reads as finished
		// rather than as everybody waiting.
		return s.VoteOpen
	}
	return false
}

// OwesAction reports whether the table is waiting on this seat in phase p.
//
// It is exactly Alive && !HasActed(p), written once, so the two answers cannot
// drift apart. A dead seat owes nothing: it cannot act, so waiting on it would
// be a lie told by the UI.
func (s *Seat) OwesAction(p Phase) bool {
	return s.Alive && !s.HasActed(p)
}

// IsAbsent reports whether this seat let a phase deadline pass without acting.
//
// Absence is a separate fact from death: it is a public mark on a seat that is
// still alive, and it is the only thing a stake is forfeited for.
func (s *Seat) IsAbsent() bool {
	return s.Absent
}

// HasRevealed reports whether this seat has opened the commitment that phase p
// is about: the night action in NIGHT, the vote from DAWN onwards.
//
// This is a fact about the record, not about the seat's standing: "acted" and
// "revealed" are different facts, because a commitment is acted on when it is
// submitted and stays sealed until its author opens it. A seat can therefore
// have acted without having revealed, which is exactly what separates COMMITTED
// from REVEALED on the board.
func (s *Seat) HasRevealed(p Phase) bool {
	switch p {
	case PhaseNight:
		return s.NightOpen
	case PhaseDawn, PhaseVote, PhaseReveal, PhaseDone:
		return s.VoteOpen
	}
	return false
}

// HasUnrevealedCommitment reports whether this seat acted in phase p and then
// never opened what it committed.
//
// It is the condition the phase machine records as UNREVEALED when a phase is
// forced forward. A dead seat reports false: it is no longer part of the phase,
// so an old commitment left sealed is history, not a pending failure.
func (s *Seat) HasUnrevealedCommitment(p Phase) bool {
	return s.Alive && s.HasActed(p) && !s.HasRevealed(p)
}

// AllLivingActed reports whether every living seat has done the work of phase p.
//
// A table with no living seats has nothing outstanding, so it reports true: the
// alternative would be a phase that can never close.
func (g *Game) AllLivingActed(p Phase) bool {
	for i := range g.Seats {
		if g.Seats[i].OwesAction(p) {
			return false
		}
	}
	return true
}

// AllLivingRevealed reports whether every living seat has opened the commitment
// that phase p is about.
//
// This is the condition the phase machine uses to close NIGHT and VOTE by
// itself. A dead seat is skipped rather than counted as unrevealed: it can never
// open anything, so counting it would leave the phase open forever. A living
// seat that never committed has also not revealed, so it holds the phase open
// exactly as an unopened commitment does.
func (g *Game) AllLivingRevealed(p Phase) bool {
	for i := range g.Seats {
		s := &g.Seats[i]
		if s.Alive && !s.HasRevealed(p) {
			return false
		}
	}
	return true
}

// CountActed is how many living seats have done the work of phase p.
//
// The denominator of the progress banner is LivingCount, so the numerator must
// be over the same seats: a dead seat is not waiting on anything and is not part
// of the fraction. It is derived from HasActed rather than re-reading the
// commitments, so the banner and the chips cannot disagree.
func (g *Game) CountActed(p Phase) int {
	n := 0
	for i := range g.Seats {
		s := &g.Seats[i]
		if s.Alive && s.HasActed(p) {
			n++
		}
	}
	return n
}

// LivingCount is how many seats are still alive.
//
// This is a count, not a predicate: the progress banner needs the denominator,
// which is not something "has this seat acted?" can answer.
func (g *Game) LivingCount() int {
	n := 0
	for i := range g.Seats {
		if g.Seats[i].Alive {
			n++
		}
	}
	return n
}

// EnvelopeRecord is what the dealer claimed at reveal time, kept so a third
// party can recompute the verification without trusting this realm's summary.
type EnvelopeRecord struct {
	Index    int
	Role     string
	Salt     []byte
	Leaf     []byte // sha256(salt || role), the value hashed into the tree
	Verified bool
}

// Game is one table's full state and transcript.
type Game struct {
	ID       int64
	Title    string
	Dealer   address
	MinPlyrs int
	MaxPlyrs int
	Phase    Phase
	PhaseAt  int64 // block height the current phase was entered

	// PhaseDeadline is the height at which a stalled phase may be advanced.
	// Zero means no deadline is armed (LOBBY, DONE).
	PhaseDeadline int64

	Seats []Seat

	// RoleRoot is the dealer's commitment to the role map, published at Seal.
	RoleRoot []byte

	// Revealed is the dealer's reveal, filled at RevealRoles.
	Revealed []EnvelopeRecord

	// Verdict is the final verification result, computed at RevealRoles.
	Verdict string

	// Disputed records that the dealer's reveal failed verification. This is
	// the permanent, public record that the dealer cheated.
	Disputed bool

	// Transcript is the append-only human-readable log.
	Transcript []string
}

var (
	games  []*Game
	router *mux.Router
)

// NewGame opens a table. The caller becomes the dealer.
//
// The dealer is the only address allowed to Seal the role map and to open it at
// the end. Everything else is permissionless.
//
// # The EXP-gated cap
//
// Any dealer may open a table of up to MaxPlayersCeil seats. A dealer who has
// finished clean games may open one of up to MaxPlayersCeilEXP. This is the one
// entitlement that is capacity rather than cosmetics, and it is still not a
// purchase: EXP cannot be bought, and the ceiling is a hard constant, not a
// price. It exists so that the reward for playing well is a bigger table to
// play at, which is a thing this realm can grant without moving money around.
func NewGame(cur realm, title string, minPlayers, maxPlayers int) int64 {
	dealer := cur.Previous().Address()

	if minPlayers < MinPlayersFloor {
		panic("sandiwara: minPlayers must be at least 5")
	}
	seatCap := MaxPlayersCeil
	if EXP(dealer) >= EXPNeededCap {
		seatCap = MaxPlayersCeilEXP
	}
	if maxPlayers > seatCap {
		if seatCap == MaxPlayersCeil {
			panic("sandiwara: maxPlayers must be at most 12, or " +
				ufmt.Sprintf("%d", MaxPlayersCeilEXP) + " with " +
				ufmt.Sprintf("%d", EXPNeededCap) + " EXP")
		}
		panic("sandiwara: maxPlayers must be at most " + ufmt.Sprintf("%d", MaxPlayersCeilEXP))
	}
	if minPlayers > maxPlayers {
		panic("sandiwara: minPlayers must not exceed maxPlayers")
	}

	id := int64(len(games))
	g := &Game{
		ID:       id,
		Title:    title,
		Dealer:   dealer,
		MinPlyrs: minPlayers,
		MaxPlyrs: maxPlayers,
		Phase:    PhaseLobby,
		PhaseAt:  runtime.ChainHeight(),
	}
	games = append(games, g)
	logf(g, "table opened by %s", shortAddr(dealer))

	chain.Emit("GameOpened",
		"gameID", ufmt.Sprintf("%d", id),
		"dealer", dealer.String(),
	)

	return id
}

// game returns the game with the given id, panicking if there is none.
func game(id int64) *Game {
	if id < 0 || id >= int64(len(games)) {
		panic("sandiwara: no such game")
	}
	return games[id]
}

// seatIndex returns the index of addr in g.Seats, or -1.
func seatIndex(g *Game, addr address) int {
	for i := range g.Seats {
		if g.Seats[i].Addr == addr {
			return i
		}
	}
	return -1
}

// mustSeat returns the seat index of the caller, panicking if they have none.
func mustSeat(g *Game, addr address) int {
	i := seatIndex(g, addr)
	if i < 0 {
		panic("sandiwara: caller is not seated at this table")
	}
	return i
}

// logf appends one line to the game's transcript.
func logf(g *Game, format string, args ...any) {
	g.Transcript = append(g.Transcript, ufmt.Sprintf(format, args...))
}

// setPhase advances g to p and arms its deadline.
func setPhase(g *Game, p Phase, deadline int64) {
	g.Phase = p
	g.PhaseAt = runtime.ChainHeight()
	g.PhaseDeadline = deadline
	logf(g, "phase %s at height %d", p, g.PhaseAt)
}

// boundPayload builds the exact byte string a player's commitment covers: a
// fixed 4-byte big-endian seat index followed by the action.
//
// This is what makes a commitment non-transferable. The realm recomputes the
// hash with the *revealing* seat's index, so a player who copies somebody
// else's commitment into their own slot can never open it: they would have to
// find a salt and action that hash to it under their own index. The commitment
// is bound to the seat, and the seat is bound to the address.
func boundPayload(seat int, action []byte) []byte {
	out := make([]byte, 0, 4+len(action))
	out = append(out,
		byte(seat>>24), byte(seat>>16), byte(seat>>8), byte(seat))
	out = append(out, action...)
	return out
}

// commitMatches reports whether commitment is the hash of this seat's bound
// payload under salt.
func commitMatches(commitment []byte, seat int, payload, salt []byte) bool {
	if len(salt) != SaltSize {
		return false
	}
	return bytesEqual(acak.Commit(salt, boundPayload(seat, payload)), commitment)
}

// roleLeaf is the envelope leaf: sha256(salt || role), via acak.Commit.
func roleLeaf(role string, salt []byte) []byte {
	return acak.Commit(salt, []byte(role))
}
