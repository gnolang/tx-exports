// Package bingo is the pure game engine for BingoNight, a tavern bingo game
// whose draws come from public drand randomness that nobody can rig.
//
// The package holds every rule and no coins: card derivation, draw
// sequencing, and line checking are plain deterministic functions of their
// inputs, so the whole game is unit-testable with beacon values injected as
// arguments. The bingonight realm adds only prize custody, beacon
// verification (via the deployed drand/v0 package), caller authentication,
// and rendering.
//
// Game shape (the simplest classic version):
//   - 5x5 cards over the numbers 1..75. Column c holds numbers from
//     c*15+1 .. c*15+15 (B=1-15, I=16-30, N=31-45, G=46-60, O=61-75) and the
//     centre cell is free.
//   - One card per player, derived deterministically from a hash of
//     (game id, player). Nobody picks a card and nobody can re-roll one:
//     joining twice is rejected and the derivation has no other inputs.
//   - Joining is free. The only money in a game is the prize the organiser
//     escrows at creation. There are no entry fees, ever.
//   - At creation the game commits to a starting drand round; draw k uses
//     round startRound+k. The realm verifies each beacon before handing its
//     randomness to ApplyDraw, so the draw order is fixed before any card
//     exists and cannot be influenced by the organiser or the players.
//   - The first player to complete any of the 12 lines (5 rows, 5 columns,
//     2 diagonals) claims the whole pot. If all 75 numbers are drawn and
//     nobody claimed, the organiser may refund the prize.
package bingo

import (
	"crypto/sha256"
	"encoding/binary"
	"sort"
	"strconv"

	drand "gno.land/p/g1v4v3y2zv9dj4vn7m3ye89gpksll63263fwm28z/drand/v0"
)

// Game phases.
const (
	PhaseOpen    = 0 // players may join; no draws yet
	PhaseDrawing = 1 // at least one draw has happened; joining is closed
	PhaseEnded   = 2 // pot paid to the winner, or refunded to the organiser
)

// MaxDraws is the size of the number pool (1..75).
const MaxDraws = 75

// Card is a 5x5 bingo card, indexed [row][column]. The centre cell
// Card[2][2] is 0, the free space.
type Card [5][5]int

// DeriveCard returns the one and only card of player in game gameID. It is a
// pure function of (gameID, player): the same inputs always produce the same
// card, different players (or games) produce different cards, and there is
// no nonce or seed a player could vary to re-roll.
func DeriveCard(gameID uint64, player string) Card {
	var b [8]byte
	binary.BigEndian.PutUint64(b[:], gameID)
	buf := make([]byte, 0, 18+len(player))
	buf = append(buf, "bingonight/card/v1"...)
	buf = append(buf, b[:]...)
	buf = append(buf, player...)
	seed := sha256.Sum256(buf)

	rng := drand.NewRand(seed)
	var card Card
	for col := 0; col < 5; col++ {
		perm := rng.Perm(15)
		nums := make([]int, 5)
		for i := 0; i < 5; i++ {
			nums[i] = col*15 + perm[i] + 1
		}
		sort.Ints(nums)
		for row := 0; row < 5; row++ {
			card[row][col] = nums[row]
		}
	}
	card[2][2] = 0 // free centre
	return card
}

// Game is the full state of one bingo game.
type Game struct {
	ID         uint64
	Organiser  string
	Prize      int64 // ugnot, escrowed by the organiser at creation
	StartRound uint64
	Phase      int
	Players    []string
	cards      map[string]Card
	Drawn      []int // drawn numbers, in draw order
	drawnSet   [MaxDraws + 1]bool
	Winner     string // "" until a valid claim
	Refunded   bool   // true if the pot went back to the organiser
}

// NewGame creates a game. prize is the escrowed amount in ugnot and
// startRound is the drand round the first draw will use; both must be
// positive (a round of 0 is invalid to drand as well).
func NewGame(id uint64, organiser string, prize int64, startRound uint64) (*Game, string) {
	if organiser == "" {
		return nil, "organiser is empty"
	}
	if prize <= 0 {
		return nil, "prize must be positive"
	}
	if startRound == 0 {
		return nil, "start round must be positive"
	}
	return &Game{
		ID:         id,
		Organiser:  organiser,
		Prize:      prize,
		StartRound: startRound,
		Phase:      PhaseOpen,
		cards:      make(map[string]Card),
	}, ""
}

// Join registers player and returns their card. Joining is free, one card
// per player, and only while the game is open: a second join is rejected,
// so a card can never be re-rolled.
func (g *Game) Join(player string) (Card, string) {
	if g.Phase != PhaseOpen {
		return Card{}, "game is not open for joining"
	}
	if _, ok := g.cards[player]; ok {
		return Card{}, "player has already joined"
	}
	card := DeriveCard(g.ID, player)
	g.cards[player] = card
	g.Players = append(g.Players, player)
	return card, ""
}

// IsPlayer reports whether player has joined this game.
func (g *Game) IsPlayer(player string) bool {
	_, ok := g.cards[player]
	return ok
}

// CardOf returns the card of a joined player.
func (g *Game) CardOf(player string) (Card, bool) {
	card, ok := g.cards[player]
	return card, ok
}

// NextRound returns the drand round the next draw must use. Draws consume
// consecutive rounds starting at StartRound, so the beacon for a draw is
// fixed at creation time and a beacon for any other round is useless here.
func (g *Game) NextRound() uint64 {
	return g.StartRound + uint64(len(g.Drawn))
}

// DrawsMade returns how many numbers have been drawn.
func (g *Game) DrawsMade() int {
	return len(g.Drawn)
}

// IsDrawn reports whether n has been drawn.
func (g *Game) IsDrawn(n int) bool {
	if n < 1 || n > MaxDraws {
		return false
	}
	return g.drawnSet[n]
}

// ApplyDraw draws the next number from beacon randomness already verified
// by the caller (the realm checks the drand signature first). The number is
// chosen uniformly from the numbers not yet drawn, so a draw never repeats.
// It returns the drawn number.
func (g *Game) ApplyDraw(randomness [32]byte) (int, string) {
	if g.Phase == PhaseEnded {
		return 0, "game has ended"
	}
	if len(g.Drawn) >= MaxDraws {
		return 0, "all numbers have been drawn"
	}
	seed := drand.Derive(randomness, "bingonight/"+strconv.FormatUint(g.ID, 10)+"/draw")
	rng := drand.NewRand(seed)
	remaining := make([]int, 0, MaxDraws-len(g.Drawn))
	for n := 1; n <= MaxDraws; n++ {
		if !g.drawnSet[n] {
			remaining = append(remaining, n)
		}
	}
	n := remaining[rng.IntN(len(remaining))]
	g.drawnSet[n] = true
	g.Drawn = append(g.Drawn, n)
	g.Phase = PhaseDrawing
	return n, ""
}

// marked reports whether a card cell counts towards a line: the free centre
// always counts, any other cell counts once its number has been drawn.
func (g *Game) marked(n int) bool {
	return n == 0 || (n >= 1 && n <= MaxDraws && g.drawnSet[n])
}

// WinningLine returns the index of the first complete line on player's
// card, or -1 if there is none. Lines are indexed 0-4 for rows, 5-9 for
// columns, 10 for the main diagonal and 11 for the anti-diagonal.
func (g *Game) WinningLine(player string) int {
	card, ok := g.cards[player]
	if !ok {
		return -1
	}
	for line := 0; line < 12; line++ {
		if g.lineComplete(card, line) {
			return line
		}
	}
	return -1
}

func (g *Game) lineComplete(card Card, line int) bool {
	switch {
	case line < 5: // row
		for col := 0; col < 5; col++ {
			if !g.marked(card[line][col]) {
				return false
			}
		}
	case line < 10: // column
		col := line - 5
		for row := 0; row < 5; row++ {
			if !g.marked(card[row][col]) {
				return false
			}
		}
	case line == 10: // main diagonal
		for i := 0; i < 5; i++ {
			if !g.marked(card[i][i]) {
				return false
			}
		}
	default: // anti-diagonal
		for i := 0; i < 5; i++ {
			if !g.marked(card[i][4-i]) {
				return false
			}
		}
	}
	return true
}

// Claim settles the game in favour of player if their card holds a complete
// line, and returns the payout (the whole escrowed prize). The first valid
// claim ends the game; every later claim is rejected.
func (g *Game) Claim(player string) (int64, string) {
	if g.Phase == PhaseEnded {
		return 0, "game has ended"
	}
	if !g.IsPlayer(player) {
		return 0, "caller is not a player in this game"
	}
	if g.WinningLine(player) < 0 {
		return 0, "no complete line on this card"
	}
	g.Winner = player
	g.Phase = PhaseEnded
	return g.Prize, ""
}

// Refund returns the prize to the organiser. It is only possible once every
// number has been drawn and nobody has claimed: while a claim is still
// possible the pot stays locked.
func (g *Game) Refund(caller string) (int64, string) {
	if caller != g.Organiser {
		return 0, "only the organiser can refund"
	}
	if g.Phase == PhaseEnded {
		return 0, "game has ended"
	}
	if len(g.Drawn) < MaxDraws {
		return 0, "draws are not exhausted yet"
	}
	g.Refunded = true
	g.Phase = PhaseEnded
	return g.Prize, ""
}
