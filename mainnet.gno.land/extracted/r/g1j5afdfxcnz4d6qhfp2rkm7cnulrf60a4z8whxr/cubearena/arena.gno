// Package arena is Cube Arena: a fully on-chain Rubik's cube speed-solving
// tournament on gno.land.
//
// Anyone opens a round (optionally sponsoring a GNOT prize). The realm derives
// the scramble from on-chain entropy, players commit sha256(solution|salt) in
// secret, then reveal. The realm replays every revealed solution on its own
// cube model, and the shortest valid solution (half-turn metric) wins the pot.
// Ties go to whoever committed first. No oracle, no server, no admin.
package cubearena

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

	"gno.land/p/g1j5afdfxcnz4d6qhfp2rkm7cnulrf60a4z8whxr/cube"
	"gno.land/p/nt/avl/v0"
)

const (
	ScrambleLen = 25
	MinWindow   = 2 * time.Minute
	MaxWindow   = 7 * 24 * time.Hour
	MaxEntryFee = 1_000_000_000 // 1000 GNOT, sanity cap
	denom       = "ugnot"
)

type Phase int

const (
	PhaseCommit Phase = iota
	PhaseReveal
	PhaseDone
)

func (p Phase) String() string {
	switch p {
	case PhaseCommit:
		return "commit"
	case PhaseReveal:
		return "reveal"
	}
	return "finished"
}

type Entry struct {
	Player    address
	Hash      string
	Order     int // commit order, for tie-breaks
	Revealed  bool
	Moves     string
	MoveCount int
}

type Round struct {
	ID          int
	Creator     address
	Title       string
	Seed        string // hex
	Scramble    string
	State       string // facelets after the scramble
	Opened      time.Time
	CommitEnd   time.Time
	RevealEnd   time.Time
	EntryFee    int64    // ugnot
	Pot         int64    // ugnot
	entries     avl.Tree // address -> *Entry
	order       []address
	Finalized   bool
	Winner      address
	WinnerMoves int
}

type Player struct {
	Addr     address
	Played   int
	Solved   int
	Wins     int
	Best     int // fewest moves ever in a valid reveal; 0 = none
	EarnedUg int64
}

var (
	rounds    avl.Tree // id (zero-padded) -> *Round
	players   avl.Tree // address -> *Player
	nextID    = 1
	entropy   []byte // rolling pool: every revealed salt is mixed in
	realmPath string
)

func init() {
	realmPath = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
	h := sha256.Sum256([]byte("cube-arena-genesis|" + runtime.ChainID()))
	entropy = h[:]
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 8 {
		s = "0" + s
	}
	return s
}

func getRound(id int) *Round {
	v := rounds.Get(key(id))
	ok := v != nil
	if !ok {
		panic("round not found")
	}
	return v.(*Round)
}

func (r *Round) phase(now time.Time) Phase {
	if r.Finalized || !now.Before(r.RevealEnd) {
		return PhaseDone
	}
	if now.Before(r.CommitEnd) {
		return PhaseCommit
	}
	return PhaseReveal
}

func getPlayer(a address) *Player {
	v := players.Get(a.String())
	ok := v != nil
	if ok {
		return v.(*Player)
	}
	p := &Player{Addr: a}
	players.Set(a.String(), p)
	return p
}

// receivedUgnot returns the ugnot attached to a direct user call.
// Only `gnokey maketx call` (or a wallet call) is accepted for payments, so the
// OriginSend envelope really landed in this realm (same guard as atomicswap).
func receivedUgnot(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("payments only accepted from a direct user call")
	}
	var total int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("only ugnot accepted")
		}
		total += c.Amount
	}
	return total
}

// CommitHash is the commitment a player must submit:
// hex(sha256("<roundID>|<normalized moves>|<salt>|<player address>")).
// Binding the address means nobody can copy someone else's commitment.
// Compute it locally (see tools/commit.py); calling this via a public RPC
// node would reveal your moves to that node.
func CommitHash(roundID int, moves, salt string, player address) string {
	msg := strconv.Itoa(roundID) + "|" + cube.Normalize(moves) + "|" + salt + "|" + player.String()
	h := sha256.Sum256([]byte(msg))
	return hex.EncodeToString(h[:])
}

// OpenRound starts a new round. Attach ugnot with -send to sponsor the prize.
// commitMinutes / revealMinutes set the two windows; entryFee (ugnot, may be 0)
// is what each player must attach to Commit and is added to the pot.
func OpenRound(cur realm, title string, commitMinutes, revealMinutes int, entryFee int64) int {
	creator := cur.Previous().Address()
	cw := time.Duration(commitMinutes) * time.Minute
	rw := time.Duration(revealMinutes) * time.Minute
	if cw < MinWindow || cw > MaxWindow || rw < MinWindow || rw > MaxWindow {
		panic("windows must be between 2 minutes and 7 days")
	}
	if entryFee < 0 || entryFee > MaxEntryFee {
		panic("invalid entry fee")
	}
	if len(title) > 80 {
		panic("title too long")
	}
	pot := receivedUgnot(cur)
	now := time.Now()
	id := nextID
	nextID++

	// Seed: chain id, height, block time, creator, round id and the rolling
	// entropy pool fed by every previously revealed (secret until reveal) salt.
	seedMsg := runtime.ChainID() + "|" + strconv.FormatInt(runtime.ChainHeight(), 10) + "|" +
		strconv.FormatInt(now.UnixNano(), 10) + "|" + creator.String() + "|" + strconv.Itoa(id) + "|" + hex.EncodeToString(entropy)
	seed := sha256.Sum256([]byte(seedMsg))
	sc := cube.Scramble(seed[:], ScrambleLen)

	r := &Round{
		ID:        id,
		Creator:   creator,
		Title:     title,
		Seed:      hex.EncodeToString(seed[:]),
		Scramble:  cube.Join(sc),
		State:     cube.Apply(cube.Solved, sc),
		Opened:    now,
		CommitEnd: now.Add(cw),
		RevealEnd: now.Add(cw + rw),
		EntryFee:  entryFee,
		Pot:       pot,
	}
	rounds.Set(key(id), r)
	chain.Emit("RoundOpened", "id", strconv.Itoa(id), "creator", creator.String(), "scramble", r.Scramble, "pot", strconv.FormatInt(pot, 10))
	return id
}

// Sponsor adds the attached ugnot to a round's pot while it is still open.
func Sponsor(cur realm, roundID int) {
	r := getRound(roundID)
	if r.phase(time.Now()) == PhaseDone {
		panic("round is over")
	}
	amt := receivedUgnot(cur)
	if amt <= 0 {
		panic("attach ugnot with -send")
	}
	r.Pot += amt
	chain.Emit("Sponsored", "id", strconv.Itoa(roundID), "by", cur.Previous().Address().String(), "amount", strconv.FormatInt(amt, 10))
}

// Commit registers (or replaces) your secret solution commitment.
// The first commit must carry exactly the round's entry fee.
func Commit(cur realm, roundID int, hash string) {
	player := cur.Previous().Address()
	r := getRound(roundID)
	if r.phase(time.Now()) != PhaseCommit {
		panic("commit window closed")
	}
	if len(hash) != 64 {
		panic("hash must be 64 hex chars")
	}
	if _, err := hex.DecodeString(hash); err != nil {
		panic("hash must be hex")
	}
	paid := receivedUgnot(cur)
	if v := r.entries.Get(player.String()); v != nil {
		if paid != 0 {
			panic("already entered; resubmit without -send")
		}
		v.(*Entry).Hash = hash // allowed to improve before the window closes
		return
	}
	if paid != r.EntryFee {
		panic("entry fee is " + strconv.FormatInt(r.EntryFee, 10) + "ugnot")
	}
	r.Pot += paid
	e := &Entry{Player: player, Hash: hash, Order: len(r.order)}
	r.entries.Set(player.String(), e)
	r.order = append(r.order, player)
	getPlayer(player).Played++
	chain.Emit("Committed", "id", strconv.Itoa(roundID), "player", player.String())
}

// Reveal discloses your moves and salt. The realm checks the commitment, then
// replays the moves on the round's scrambled cube; only a real solve counts.
func Reveal(cur realm, roundID int, moves, salt string) int {
	player := cur.Previous().Address()
	r := getRound(roundID)
	if r.phase(time.Now()) != PhaseReveal {
		panic("not in reveal window")
	}
	v := r.entries.Get(player.String())
	ok := v != nil
	if !ok {
		panic("no commitment from you")
	}
	e := v.(*Entry)
	if e.Revealed {
		panic("already revealed")
	}
	if len(salt) < 8 || len(salt) > 128 {
		panic("salt must be 8-128 chars")
	}
	parsed, perr := cube.Parse(moves)
	if perr != "" {
		panic(perr)
	}
	if CommitHash(roundID, moves, salt, player) != e.Hash {
		panic("reveal does not match commitment")
	}
	if !cube.IsSolved(cube.Apply(r.State, parsed)) {
		panic("those moves do not solve the scramble")
	}
	e.Revealed = true
	e.Moves = cube.Join(parsed)
	e.MoveCount = len(parsed)

	h := sha256.Sum256(append(entropy, []byte("|"+salt+"|"+player.String())...))
	entropy = h[:]

	p := getPlayer(player)
	p.Solved++
	if p.Best == 0 || e.MoveCount < p.Best {
		p.Best = e.MoveCount
	}
	chain.Emit("Revealed", "id", strconv.Itoa(roundID), "player", player.String(), "moves", strconv.Itoa(e.MoveCount))
	return e.MoveCount
}

func (r *Round) best() *Entry {
	var best *Entry
	for _, a := range r.order {
		v := r.entries.Get(a.String())
		e := v.(*Entry)
		if !e.Revealed {
			continue
		}
		if best == nil || e.MoveCount < best.MoveCount || (e.MoveCount == best.MoveCount && e.Order < best.Order) {
			best = e
		}
	}
	return best
}

// Finalize closes a round after its reveal window and pays the pot to the
// winner. With no valid solve, the pot goes back to the round's creator.
// Anyone may call it.
func Finalize(cur realm, roundID int) address {
	r := getRound(roundID)
	if r.Finalized {
		panic("already finalized")
	}
	if time.Now().Before(r.RevealEnd) {
		panic("reveal window still open")
	}
	r.Finalized = true
	to := r.Creator
	if b := r.best(); b != nil {
		r.Winner = b.Player
		r.WinnerMoves = b.MoveCount
		to = b.Player
		p := getPlayer(b.Player)
		p.Wins++
		p.EarnedUg += r.Pot
	}
	if r.Pot > 0 {
		bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		bk.SendCoins(cur.Address(), to, chain.Coins{{denom, r.Pot}})
	}
	chain.Emit("Finalized", "id", strconv.Itoa(roundID), "winner", r.Winner.String(), "paid", strconv.FormatInt(r.Pot, 10), "to", to.String())
	return r.Winner
}

// Preview returns the facelet state after applying moves to a round's scramble,
// and whether it is solved. Read-only; handy for bots and AI agents via qeval.
func Preview(roundID int, moves string) (string, bool) {
	r := getRound(roundID)
	s := cube.ApplySeq(r.State, moves)
	return s, cube.IsSolved(s)
}

// ScrambleState returns a round's scramble and facelet string (Kociemba order),
// ready to feed to any solver.
func ScrambleState(roundID int) (string, string) {
	r := getRound(roundID)
	return r.Scramble, r.State
}
