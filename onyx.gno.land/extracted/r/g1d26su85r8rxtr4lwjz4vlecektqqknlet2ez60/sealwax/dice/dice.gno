// Package dice is a provably fair dice table built on sealwax's multi-party
// randomness. Every player seals a secret (any "lucky words" plus a random
// salt). Once everybody has opened their secret, all secrets are hashed
// together into a seed and each player's two dice are drawn from it.
//
// No player, validator or the table host can predict the roll as long as one
// player's salt was random and secret.
//
// Selective abort: a player (or someone holding several seats) who reveals
// last could compute the roll and decide which of their seats to open. To
// remove that choice, a table only rolls when *every* seat is opened: if
// anyone stays silent the table is void and the quitters are named. A
// quitter can therefore veto a roll in public, but never pick one. Hosts can
// make a table private with a player allowlist so strangers can't grab seats.
package dice

import (
	"chain"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxNameLen  = 60
	MaxWordsLen = 64
	MaxPlayers  = 32
	MaxWindow   = 200_000
)

type table struct {
	id        int
	host      address
	name      string
	players   map[address]bool // optional allowlist; nil = open table
	round     *sealwax.Round
	createdAt int64
}

var (
	tables avl.Tree // key(id) -> *table
	nextID int
)

// NewTable opens a dice table. players is an optional allowlist of addresses
// separated by commas or spaces (empty = open table). Players can join (seal)
// for commitBlocks blocks and then reveal for revealBlocks blocks.
func NewTable(cur realm, name, players string, commitBlocks, revealBlocks int64) int {
	rejectCoins(cur)
	name = strings.TrimSpace(name)
	allow := parsePlayers(players)
	if name == "" || len(name) > MaxNameLen {
		panic("name must be 1-" + strconv.Itoa(MaxNameLen) + " bytes")
	}
	if commitBlocks < 1 || commitBlocks > MaxWindow || revealBlocks < 1 || revealBlocks > MaxWindow {
		panic("phase lengths must be 1-" + strconv.Itoa(MaxWindow) + " blocks")
	}
	nextID++
	id := nextID
	h := height()
	round, err := sealwax.NewRound(0, cur, strconv.Itoa(id), sealwax.Config{
		CommitEnd:   h + commitBlocks,
		RevealEnd:   h + commitBlocks + revealBlocks,
		MaxEntries:  MaxPlayers,
		MaxValueLen: MaxWordsLen,
	})
	if err != nil {
		panic(err)
	}
	t := &table{id: id, host: cur.Previous().Address(), name: name, players: allow, round: round, createdAt: h}
	tables.Set(key(id), t)
	chain.Emit("TableOpened", "id", strconv.Itoa(id), "round", round.ID())
	return id
}

// Join takes a seat with a sealed secret:
// seal = sha256 hex of "sealwax/v1|<round>|<your address>|<len(words)>|<words>|<salt>".
func Join(cur realm, id int, seal string) {
	rejectCoins(cur)
	t := mustTable(id)
	if t.players != nil && !t.players[cur.Previous().Address()] {
		panic("this is a private table")
	}
	if err := t.round.Commit(0, cur, seal); err != nil {
		panic(err)
	}
	chain.Emit("PlayerJoined", "id", strconv.Itoa(id), "player", string(cur.Previous().Address()))
}

// Reveal opens the caller's secret.
func Reveal(cur realm, id int, words, salt string) {
	rejectCoins(cur)
	t := mustTable(id)
	if _, err := t.round.Reveal(0, cur, words, salt); err != nil {
		panic(err)
	}
	chain.Emit("SecretOpened", "id", strconv.Itoa(id), "player", string(cur.Previous().Address()))
}

// Roll is one player's result.
type Roll struct {
	Seq    int
	Player address
	Die1   int
	Die2   int
}

// Total returns the sum of both dice.
func (r Roll) Total() int { return r.Die1 + r.Die2 }

// Outcome is the final result of a table.
type Outcome struct {
	Void      bool // somebody did not open: no roll
	SeedHex   string
	Rolls     []Roll // opened players, commit order
	Winner    address
	TieBreak  bool  // winner chosen among several equal totals
	Seating   []int // indexes into Rolls: a fair random seating order
	Forfeited []address
}

// Result returns the outcome of a closed table. ok is false while the table
// is still open or when nobody joined. A table where somebody did not open
// their secret is Void (no rolls, quitters listed in Forfeited).
func Result(id int) (out Outcome, ok bool) {
	return mustTable(id).outcome()
}

// RoundID returns the sealwax round ID of a table (needed to build a seal).
func RoundID(id int) string { return mustTable(id).round.ID() }

func (t *table) outcome() (Outcome, bool) {
	if !t.round.IsClosed() || t.round.Size() == 0 {
		return Outcome{}, false
	}
	if !t.round.Complete() {
		out := Outcome{Void: true}
		for _, e := range t.round.Sealed() {
			out.Forfeited = append(out.Forfeited, e.Who)
		}
		return out, true
	}
	seed, err := t.round.Seed()
	if err != nil {
		return Outcome{}, false
	}
	out := Outcome{SeedHex: hex.EncodeToString(seed)}
	best := 0
	var top []int
	for _, e := range t.round.Opened() {
		r := Roll{
			Seq:    e.Seq,
			Player: e.Who,
			Die1:   sealwax.Draw(seed, "die1/"+string(e.Who), 6) + 1,
			Die2:   sealwax.Draw(seed, "die2/"+string(e.Who), 6) + 1,
		}
		out.Rolls = append(out.Rolls, r)
		idx := len(out.Rolls) - 1
		switch {
		case r.Total() > best:
			best = r.Total()
			top = []int{idx}
		case r.Total() == best:
			top = append(top, idx)
		}
	}
	w := top[0]
	if len(top) > 1 {
		out.TieBreak = true
		w = top[sealwax.Draw(seed, "tiebreak", len(top))]
	}
	out.Winner = out.Rolls[w].Player
	out.Seating = sealwax.Shuffle(seed, "seating", len(out.Rolls))
	return out, true
}

func parsePlayers(s string) map[address]bool {
	fields := strings.FieldsFunc(s, func(r rune) bool { return r == ',' || r == ' ' || r == '\n' || r == ';' })
	if len(fields) == 0 {
		return nil
	}
	if len(fields) > MaxPlayers {
		panic("at most " + strconv.Itoa(MaxPlayers) + " players")
	}
	m := map[address]bool{}
	for _, f := range fields {
		a := address(f)
		if !a.IsValid() {
			panic("invalid player address: " + f)
		}
		m[a] = true
	}
	return m
}

func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept coins")
	}
}

func mustTable(id int) *table {
	v := tables.Get(key(id))
	if v == nil {
		panic("table not found")
	}
	return v.(*table)
}

func key(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 8-len(s)) + s
}
