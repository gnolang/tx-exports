package onewrongstep

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// TimeoutBlocks: if no reveal lands this many blocks after a step, the player may ClaimTimeout.
const TimeoutBlocks int64 = 100

// MaxDecksPerCall caps AddDecks so one call stays well inside gas limits.
const MaxDecksPerCall = 50

type Status int

const (
	StatusActive    Status = iota + 1
	StatusLost             // stepped on a trap
	StatusCashedOut        // left with the current multiplier
	StatusWon              // cleared all rows
	StatusTimedOut         // the resolver stalled; pending step counted as safe, then cashed out
	StatusForfeited        // abandoned by the player
)

func (s Status) String() string {
	switch s {
	case StatusActive:
		return "active"
	case StatusLost:
		return "lost"
	case StatusCashedOut:
		return "cashed_out"
	case StatusWon:
		return "won"
	case StatusTimedOut:
		return "timed_out"
	case StatusForfeited:
		return "forfeited"
	}
	return "unknown"
}

type Game struct {
	ID         int
	Player     address
	ClientSeed string
	Commitment []byte   // C = sha256(s1), committed by the house before the game existed
	Seeds      [][]byte // revealed links s1, s2, ... (one per resolved row, more after PublishBoard)
	Masks      []uint8  // trap mask per revealed row, same length as Seeds
	Path       []int    // column chosen on each row the player stepped on (incl. a pending one)

	Row           int // safe rows cleared
	Pending       bool
	PendingCol    int
	PendingHeight int64

	Status        Status
	MultiplierBps int64 // current multiplier; final multiplier once ended (0 if lost)
	Points        int64
	StartHeight   int64
	EndHeight     int64
}

// lastLink is the chain value the next revealed seed must hash to.
func (g *Game) lastLink() []byte {
	if len(g.Seeds) == 0 {
		return g.Commitment
	}
	return g.Seeds[len(g.Seeds)-1]
}

type Stats struct {
	Player   address
	Runs     int
	Wins     int
	Cashouts int
	Losses   int
	Points   int64
	BestBps  int64
	BestRow  int
}

var (
	admin     address
	house     address
	realmLink string // "/r/..." for links in Render

	games       = avl.NewTree() // padID(gameID) -> *Game
	gameCount   int
	activeGames = avl.NewTree() // player address -> gameID (int)
	unpublished = avl.NewTree() // padID(gameID) -> *Game, ended games whose full board is not public yet

	decks       = avl.NewTree() // padID(deckSeq) -> commitment []byte, FIFO
	deckHead    int             // next deck to hand out
	deckTail    int             // next free deck slot
	commitments = avl.NewTree() // hex(commitment) -> true, rejects reuse

	players     = avl.NewTree() // player address -> *Stats
	totalPoints int64
)

func init() {
	admin = unsafe.PreviousRealm().Address()
	house = admin
	realmLink = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

// ---------- player actions ----------

// Start begins a run for the caller and returns its game id. clientSeed (1-64 chars of
// [A-Za-z0-9_-]) is mixed into every row, so the house cannot pick a board in advance.
func Start(cur realm, clientSeed string) int {
	caller := cur.Previous().Address()
	if !validClientSeed(clientSeed) {
		panic("client seed must be 1-64 characters of A-Z, a-z, 0-9, _ or -")
	}
	if id := ActiveGameOf(caller.String()); id != 0 {
		panic("game " + strconv.Itoa(id) + " is still active: step, cash out or forfeit it first")
	}
	if deckHead == deckTail {
		panic("no decks available right now, try again in a minute")
	}

	commit := decks.Get(padID(deckHead)).([]byte)
	decks.Remove(padID(deckHead))
	deckHead++

	gameCount++
	g := &Game{
		ID:            gameCount,
		Player:        caller,
		ClientSeed:    clientSeed,
		Commitment:    commit,
		Status:        StatusActive,
		MultiplierBps: BPS,
		StartHeight:   runtime.ChainHeight(),
	}
	games.Set(padID(g.ID), g)
	activeGames.Set(caller.String(), g.ID)
	statsOf(caller).Runs++

	chain.Emit("GameStarted", "id", strconv.Itoa(g.ID), "player", caller.String(),
		"commitment", hex.EncodeToString(commit), "clientSeed", clientSeed)
	return g.ID
}

// Step picks tile col (0-4) on the next row. The result arrives with the resolver's Reveal.
func Step(cur realm, col int) {
	g := mustActive(cur.Previous().Address())
	if g.Pending {
		panic("a step is already waiting for its reveal")
	}
	if col < 0 || col >= Cols {
		panic("column must be 0-4")
	}
	g.Pending = true
	g.PendingCol = col
	g.PendingHeight = runtime.ChainHeight()
	g.Path = append(g.Path, col)
	// No separate pending index: the resolver finds waiting steps through activeGames (see eachPending),
	// so a step only rewrites the game itself. This keeps the player's storage deposit per step small.

	chain.Emit("StepRequested", "id", strconv.Itoa(g.ID), "row", strconv.Itoa(g.Row), "col", strconv.Itoa(col))
}

// CashOut ends the run with the current multiplier. Needs at least one safe row and no pending step.
func CashOut(cur realm) {
	g := mustActive(cur.Previous().Address())
	if g.Pending {
		panic("a step is waiting for its reveal")
	}
	if g.Row == 0 {
		panic("clear at least one row before cashing out")
	}
	end(g, StatusCashedOut, g.MultiplierBps)
}

// ClaimTimeout: if the pending step got no reveal for TimeoutBlocks, it counts as safe and the
// run cashes out at the next multiplier. Stalling never helps the house.
func ClaimTimeout(cur realm) {
	g := mustActive(cur.Previous().Address())
	if !g.Pending {
		panic("no pending step")
	}
	if runtime.ChainHeight() <= g.PendingHeight+TimeoutBlocks {
		panic("the resolver still has time: wait " + strconv.Itoa(int(g.PendingHeight+TimeoutBlocks-runtime.ChainHeight()+1)) + " more blocks")
	}
	g.Pending = false
	g.Row++
	end(g, StatusTimedOut, MultiplierAfter(g.Row))
}

// Forfeit abandons the caller's active run (scores 0), e.g. to start over.
func Forfeit(cur realm) {
	g := mustActive(cur.Previous().Address())
	g.Pending = false
	end(g, StatusForfeited, 0)
}

// ---------- resolver / anyone ----------

// Reveal settles game gameID's pending step with the next hash-chain seed (64 hex chars).
// Anyone may send it: only the right preimage passes the check.
func Reveal(cur realm, gameID int, seedHex string) {
	g := mustGame(gameID)
	if g.Status != StatusActive || !g.Pending {
		panic("game has no pending step")
	}
	seed := decodeSeed(seedHex)
	if !linksTo(seed, g.lastLink()) {
		panic("seed does not match the committed chain")
	}
	row := g.Row
	mask := RowMask(seed, g.ClientSeed, g.ID, row)
	g.Seeds = append(g.Seeds, seed)
	g.Masks = append(g.Masks, mask)
	g.Pending = false

	trap := IsTrap(mask, g.PendingCol)
	chain.Emit("StepResolved", "id", strconv.Itoa(g.ID), "row", strconv.Itoa(row),
		"col", strconv.Itoa(g.PendingCol), "trap", strconv.FormatBool(trap), "mask", strconv.Itoa(int(mask)))
	if trap {
		end(g, StatusLost, 0)
		return
	}
	g.Row++
	g.MultiplierBps = MultiplierAfter(g.Row)
	if g.Row == Rows {
		end(g, StatusWon, g.MultiplierBps)
	}
}

// PublishBoard reveals the rest of an ended game's board. seedHex must be a deeper link of the
// game's chain (normally s9); the realm hashes it down to the last verified link.
func PublishBoard(cur realm, gameID int, seedHex string) {
	g := mustGame(gameID)
	if g.Status == StatusActive {
		panic("game is still active")
	}
	known := len(g.Seeds)
	if known >= Rows {
		panic("board already public")
	}
	seed := decodeSeed(seedHex)

	// chainBack[i] = sha256^i(seed). Find d with sha256^d(seed) == lastLink.
	target := g.lastLink()
	chainBack := [][]byte{seed}
	depth := 0
	for i := 1; i <= Rows-known; i++ {
		prev := chainBack[i-1]
		if linksTo(prev, target) {
			depth = i
			break
		}
		h := sha256Sum(prev)
		chainBack = append(chainBack, h)
	}
	if depth == 0 {
		panic("seed is not a deeper link of this game's chain")
	}
	// chainBack[depth-1] is s(known+1), chainBack[0] is s(known+depth).
	for j := depth - 1; j >= 0; j-- {
		row := len(g.Seeds)
		g.Seeds = append(g.Seeds, chainBack[j])
		g.Masks = append(g.Masks, RowMask(chainBack[j], g.ClientSeed, g.ID, row))
	}
	if len(g.Seeds) >= Rows {
		unpublished.Remove(padID(g.ID))
	}
	chain.Emit("BoardPublished", "id", strconv.Itoa(g.ID), "rows", strconv.Itoa(len(g.Seeds)))
}

// ---------- house / admin ----------

// AddDecks queues hash-chain commitments, comma separated, 64 hex chars each. House only.
func AddDecks(cur realm, csv string) {
	if cur.Previous().Address() != house {
		panic("only the house can add decks")
	}
	parts := strings.Split(csv, ",")
	if len(parts) > MaxDecksPerCall {
		panic("at most " + strconv.Itoa(MaxDecksPerCall) + " decks per call")
	}
	for _, p := range parts {
		p = strings.ToLower(strings.TrimSpace(p))
		c := decodeSeed(p)
		if commitments.Has(p) {
			panic("commitment already used: " + p)
		}
		commitments.Set(p, true)
		decks.Set(padID(deckTail), c)
		deckTail++
	}
	chain.Emit("DecksAdded", "count", strconv.Itoa(len(parts)), "available", strconv.Itoa(deckTail-deckHead))
}

func SetHouse(cur realm, addr address) {
	mustAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	house = addr
}

func SetAdmin(cur realm, addr address) {
	mustAdmin(cur.Previous().Address())
	if !addr.IsValid() {
		panic("invalid address")
	}
	admin = addr
}

// ---------- read-only helpers (vm/qeval) ----------

// ActiveGameOf returns the player's active game id, or 0.
func ActiveGameOf(addr string) int {
	v := activeGames.Get(addr)
	if v == nil {
		return 0
	}
	return v.(int)
}

func DecksAvailable() int   { return deckTail - deckHead }
func GameCount() int        { return gameCount }
func House() string         { return house.String() }
func Admin() string         { return admin.String() }
func PendingCount() int {
	n := 0
	eachPending(func(*Game) bool { n++; return false })
	return n
}
func UnpublishedCount() int { return unpublished.Size() }

// ---------- internals ----------

func end(g *Game, s Status, multBps int64) {
	g.Status = s
	g.MultiplierBps = multBps
	g.Points = multBps / 100
	g.EndHeight = runtime.ChainHeight()
	activeGames.Remove(g.Player.String())
	if len(g.Seeds) < Rows {
		unpublished.Set(padID(g.ID), g)
	}

	st := statsOf(g.Player)
	st.Points += g.Points
	totalPoints += g.Points
	switch s {
	case StatusWon:
		st.Wins++
	case StatusCashedOut, StatusTimedOut:
		st.Cashouts++
	default:
		st.Losses++
	}
	if multBps > st.BestBps {
		st.BestBps = multBps
	}
	if g.Row > st.BestRow {
		st.BestRow = g.Row
	}
	chain.Emit("GameEnded", "id", strconv.Itoa(g.ID), "status", s.String(),
		"rows", strconv.Itoa(g.Row), "multiplierBps", strconv.FormatInt(multBps, 10))
}

func statsOf(addr address) *Stats {
	v := players.Get(addr.String())
	if v != nil {
		return v.(*Stats)
	}
	st := &Stats{Player: addr}
	players.Set(addr.String(), st)
	return st
}

func mustGame(id int) *Game {
	v := games.Get(padID(id))
	if v == nil {
		panic("game " + strconv.Itoa(id) + " not found")
	}
	return v.(*Game)
}

func mustActive(caller address) *Game {
	id := ActiveGameOf(caller.String())
	if id == 0 {
		panic("you have no active game: call Start first")
	}
	return mustGame(id)
}

func mustAdmin(caller address) {
	if caller != admin {
		panic("admin only")
	}
}

// padID makes ids sort numerically as avl keys.
func padID(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

// eachPending calls fn for every active game with a step waiting for its reveal, in player-address
// order, until fn returns true. Active games are few (one per player), so this is cheap to read.
func eachPending(fn func(g *Game) bool) {
	activeGames.Iterate("", "", func(_ string, v any) bool {
		g := mustGame(v.(int))
		if !g.Pending {
			return false
		}
		return fn(g)
	})
}
