// Package tictactoe is a game against a neural net that runs on-chain.
//
// You play X and move first. In the same transaction as your move, the
// realm asks the hub's tic-tac-toe model (pinned by SHA-256) for nine move
// scores and plays O on the highest-scoring empty cell (ties go to the
// lowest cell index, the engine's own rule). Every AI move keeps a receipt:
// the model input, the scores and the chosen cell, and anyone can replay it
// for free with a vm/qeval query.
//
// Model input: 18 bits, LSB-first: bit i = X on cell i, bit 9+i = O on
// cell i (cells 0..8, row by row). Output: 9 scores, one per cell.
package tictactoe

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/r/g1sxp3p0hkwr6kx8tl59qfx4chk0gs0vgqr79m4j/xorealm/v1/hub"
)

// ModelSha256 pins the move model (18-H-9) on the hub.
const ModelSha256 = "9f481f4914b14e93501f674327fc148f299e220737d54e56506197fe2d5514d9"

// Cell contents and game states.
const (
	Empty = 0
	X     = 1
	O     = 2

	Playing = 0
	XWon    = 1
	OWon    = 2
	Draw    = 3
)

var stateNames = []string{"your move", "you won", "the AI won", "draw"}

var lines = [8][3]int{{0, 1, 2}, {3, 4, 5}, {6, 7, 8}, {0, 3, 6}, {1, 4, 7}, {2, 5, 8}, {0, 4, 8}, {2, 4, 6}}

// move is one placed mark. AI moves also keep their receipt.
type move struct {
	cell   int
	by     int    // X or O
	input  string // hex model input (AI moves only)
	scores []int  // model scores (AI moves only)
	height int64
}

type game struct {
	id     int
	player address
	board  [9]int
	moves  []move
	state  int
	model  int // hub model ID used for this game's AI moves
}

var (
	ids   seqid.ID
	games avl.Tree // key(id) -> *game
)

func key(id int) string {
	if id < 1 || id > 9999999999 {
		return ""
	}
	s := strconv.Itoa(id)
	return strings.Repeat("0", 10-len(s)) + s
}

func get(id int) *game {
	v := games.Get(key(id))
	if v == nil {
		panic("tictactoe: unknown game")
	}
	return v.(*game)
}

func model() int {
	id := hub.ByHash(ModelSha256)
	if id == 0 {
		panic("tictactoe: model not on the hub")
	}
	return id
}

// winnerOf returns X or O when that mark holds a full line, else Empty.
func winnerOf(b [9]int) int {
	for _, l := range lines {
		if b[l[0]] != Empty && b[l[0]] == b[l[1]] && b[l[1]] == b[l[2]] {
			return b[l[0]]
		}
	}
	return Empty
}

func full(b [9]int) bool {
	for _, c := range b {
		if c == Empty {
			return false
		}
	}
	return true
}

// stateOf returns the game state of board b.
func stateOf(b [9]int) int {
	switch winnerOf(b) {
	case X:
		return XWon
	case O:
		return OWon
	}
	if full(b) {
		return Draw
	}
	return Playing
}

// Input returns the model input for board b as hex (3 bytes, bits LSB-first).
func Input(b [9]int) string {
	var x uint32
	for i, c := range b {
		if c == X {
			x |= 1 << uint(i)
		} else if c == O {
			x |= 1 << uint(9+i)
		}
	}
	const digits = "0123456789abcdef"
	out := make([]byte, 6)
	for k := 0; k < 3; k++ {
		by := byte(x >> uint(8*k))
		out[2*k] = digits[by>>4]
		out[2*k+1] = digits[by&15]
	}
	return string(out)
}

// Pick returns the highest-scoring empty cell of b (ties -> lowest index),
// or -1 when the board is full.
func Pick(scores []int, b [9]int) int {
	best := -1
	for i := 0; i < 9; i++ {
		if b[i] == Empty && (best < 0 || scores[i] > scores[best]) {
			best = i
		}
	}
	return best
}

// A paid listing must not stall this realm (the hub lets the first uploader
// set a fee): with a fee, it falls back to the free read, which counts no use.
func useModel(cur realm, id int, in string) []int {
	if hub.Fee(id) == 0 {
		s, _ := hub.Use(cross(cur), id, in, 0)
		return s
	}
	s, _ := hub.EvalHexScores(id, in)
	return s
}

// NewGame starts a game for the caller, who plays X and moves first.
// It returns the game ID. Panics: "tictactoe: model not on the hub".
func NewGame(cur realm) int {
	noFunds(cur)
	m := model()
	player := cur.Previous().Address()
	id := int(ids.Next())
	games.Set(key(id), &game{id: id, player: player, model: m})
	chain.Emit("GameStarted", "game", strconv.Itoa(id), "player", player.String())
	return id
}

// Move plays X on cell (0..8) for the game's player, then the AI answers
// with O in the same transaction (unless X has just won or filled the
// board). It returns the AI's cell (-1 if it did not move) and the state:
// "your move", "you won", "the AI won" or "draw".
//
// Panics: "tictactoe: unknown game", "tictactoe: not your game",
// "tictactoe: game over", "tictactoe: bad cell", "tictactoe: cell taken".
func Move(cur realm, gameID int, cell int) (int, string) {
	noFunds(cur)
	g := get(gameID)
	if g.player != cur.Previous().Address() {
		panic("tictactoe: not your game")
	}
	if g.state != Playing {
		panic("tictactoe: game over")
	}
	if cell < 0 || cell > 8 {
		panic("tictactoe: bad cell")
	}
	if g.board[cell] != Empty {
		panic("tictactoe: cell taken")
	}
	h := runtime.ChainHeight()
	g.board[cell] = X
	g.moves = append(g.moves, move{cell: cell, by: X, height: h})
	g.state = stateOf(g.board)
	ai := -1
	if g.state == Playing {
		in := Input(g.board)
		scores := useModel(cur, g.model, in)
		ai = Pick(scores, g.board)
		g.board[ai] = O
		g.moves = append(g.moves, move{cell: ai, by: O, input: in, scores: scores, height: h})
		g.state = stateOf(g.board)
	}
	chain.Emit("Moved", "game", strconv.Itoa(gameID), "x", strconv.Itoa(cell), "o", strconv.Itoa(ai),
		"state", stateNames[g.state])
	return ai, stateNames[g.state]
}

// Board returns the board of a game as 9 characters ('.', 'X', 'O'), its
// state and the number of moves.
func Board(gameID int) (string, string, int) {
	g := get(gameID)
	b := make([]byte, 9)
	for i, c := range g.board {
		b[i] = ".XO"[c]
	}
	return string(b), stateNames[g.state], len(g.moves)
}

// Replay re-runs the pinned model on the input recorded for move n (1-based)
// of a game and returns "ok cell=<c> scores=<s>" when the scores and the
// chosen cell match the receipt, or "MISMATCH ...". Panics:
// "tictactoe: unknown game", "tictactoe: no such move",
// "tictactoe: not an AI move".
func Replay(gameID, n int) string {
	g := get(gameID)
	if n < 1 || n > len(g.moves) {
		panic("tictactoe: no such move")
	}
	m := g.moves[n-1]
	if m.by != O {
		panic("tictactoe: not an AI move")
	}
	var before [9]int
	for _, p := range g.moves[:n-1] {
		before[p.cell] = p.by
	}
	scores, _ := hub.EvalHexScores(g.model, m.input)
	return check(m, before, scores)
}

// check compares a fresh evaluation (scores on the board before the move)
// with the receipt m.
func check(m move, before [9]int, scores []int) string {
	cell := Pick(scores, before)
	got := "cell=" + strconv.Itoa(cell) + " scores=" + hub.JoinInts(scores)
	if Input(before) == m.input && cell == m.cell && hub.JoinInts(scores) == hub.JoinInts(m.scores) {
		return "ok " + got
	}
	return "MISMATCH " + got
}

// noFunds refuses ugnot attached to a call that takes none. Coins sent with a
// direct user call land in this realm, and no balance would record them.
// Calls from other realms are not affected (their coins never reach here).
// Panics: "tictactoe: this call takes no ugnot".
func noFunds(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("tictactoe: this call takes no ugnot")
	}
}
