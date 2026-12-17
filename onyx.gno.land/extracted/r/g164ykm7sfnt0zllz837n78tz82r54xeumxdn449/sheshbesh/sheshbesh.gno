// Package sheshbesh is a backgammon club on gno.land. Practise against the
// house bot with one click per turn, or play a rated duel against another
// player with dice that neither player can rig or foresee: each player
// commits to a hash chain before the game and reveals one link per move, and
// the dice come from both players' links.
package sheshbesh

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"math"
	"strconv"
	"strings"
	"time"

	bg "gno.land/p/g164ykm7sfnt0zllz837n78tz82r54xeumxdn449/backgammon"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Kind of game.
type Kind int

const (
	Practice Kind = iota // a human against the house bot
	Duel                 // two humans, rated, hash-chain dice
)

// Status of a game.
type Status int

const (
	Open      Status = iota // a duel waiting for a second player
	Playing                 // in progress
	Finished                // somebody won
	Cancelled               // a duel closed before anyone joined
)

// Turn is one entry of a game's record.
type Turn struct {
	Color  bg.Color
	D1, D2 int
	Moves  string // standard notation, or "pass"
	Height int64
}

// Game is a table at the club.
type Game struct {
	ID      int
	Kind    Kind
	Status  Status
	White   address // the player who created the table, moves first
	Black   address // the second player; empty for the house bot
	Pos     bg.Position
	ToMove  bg.Color
	D1, D2  int // dice of the side to move, once known
	Turns   []Turn
	Created time.Time
	Updated time.Time

	// duel only
	Tip       [2]string // last revealed hash-chain link of each side, hex
	Revealed  [2]int    // links each side has revealed
	MoveLimit time.Duration

	// result
	Winner   bg.Color
	Points   int    // 1 single, 2 gammon, 3 backgammon
	How      string // "bore off", "resigned", "timeout"
	EloDelta int    // rating points the winner gained (duels)
}

// Player is a club member's record.
type Player struct {
	Addr        address
	Rating      int
	Wins        int // rated duels
	Losses      int
	HouseWins   int // practice games against the bot
	HouseLosses int
	Games       []int
}

const (
	startRating   = 1500
	eloK          = 32.0
	minMoveHours  = 1
	maxMoveHours  = 168
	maxOpenDuels  = 3
	practiceLabel = "sheshbesh/practice/"
	duelLabel     = "sheshbesh/duel/"
)

var (
	games      avl.Tree // seqid string -> *Game
	players    avl.Tree // address string -> *Player
	gameIDs    seqid.ID
	houseWins  int
	houseLoses int
)

// ---- practice against the house -------------------------------------------

// NewPractice opens a practice table against the house bot. You play White
// and move first; your dice are already on the board. Returns the game id.
func NewPractice(cur realm) int {
	caller := cur.Previous().Address()
	g := newGame(Practice, caller)
	g.Status = Playing
	rollPractice(g)
	chain.Emit("NewPractice", "game", strconv.Itoa(g.ID), "player", caller.String())
	return g.ID
}

// Play makes your move in a practice game, then the house replies at once.
// moves uses standard notation from your side, e.g. "13/7 8/7" or "bar/22";
// send an empty string only when no checker can move.
func Play(cur realm, id int, moves string) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Kind != Practice {
		panic("game " + strconv.Itoa(id) + " is a duel: use Move")
	}
	if g.Status != Playing {
		panic("game " + strconv.Itoa(id) + " is over")
	}
	if caller != g.White {
		panic("only " + g.White.String() + " plays this table")
	}
	playTurn(g, bg.White, moves)
	for g.Status == Playing {
		// the house plays Black
		g.ToMove = bg.Black
		rollPractice(g)
		best := bg.BestPlay(g.Pos, bg.Black, g.D1, g.D2)
		record(g, bg.Black, best)
		if g.Status != Playing {
			break
		}
		g.ToMove = bg.White
		rollPractice(g)
		if bg.CanMove(g.Pos, bg.White, g.D1, g.D2) {
			break
		}
		record(g, bg.White, bg.Play{Result: g.Pos}) // you cannot move: pass
	}
	g.Updated = time.Now()
	chain.Emit("Play", "game", strconv.Itoa(g.ID), "turns", strconv.Itoa(len(g.Turns)))
}

// rollPractice sets the dice of the side to move. Practice dice come from
// public data (game, turn, player), so they are fair but predictable: that is
// why practice games are not rated.
func rollPractice(g *Game) {
	seed := practiceLabel + strconv.Itoa(g.ID) + "/" + strconv.Itoa(len(g.Turns)) + "/" + g.White.String() + "/" + strconv.FormatInt(g.Created.Unix(), 10)
	g.D1, g.D2 = bg.RollFrom([]byte(seed))
}

// ---- rated duels ------------------------------------------------------------

// OpenDuel opens a rated table. commit is the last link of your hash chain
// (64 hex characters, see the helper page); hoursPerMove (1-168) is how long
// each player may take per move before the other can claim the game.
func OpenDuel(cur realm, commit string, hoursPerMove int) int {
	caller := cur.Previous().Address()
	commit = mustHex(commit, "commit")
	if hoursPerMove < minMoveHours || hoursPerMove > maxMoveHours {
		panic("hoursPerMove must be between 1 and 168")
	}
	open := 0
	p := getPlayer(caller)
	if p != nil {
		for _, gid := range p.Games {
			if g := getGame(gid); g != nil && g.Status == Open {
				open++
			}
		}
	}
	if open >= maxOpenDuels {
		panic("you already have " + strconv.Itoa(open) + " open duels")
	}
	g := newGame(Duel, caller)
	g.Tip[0] = commit
	g.MoveLimit = time.Duration(hoursPerMove) * time.Hour
	chain.Emit("OpenDuel", "game", strconv.Itoa(g.ID), "white", caller.String())
	return g.ID
}

// JoinDuel takes the Black seat of an open duel. commit is the last link of
// your hash chain and first is the link before it: sha256(first) must equal
// commit. White moves first.
func JoinDuel(cur realm, id int, commit, first string) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Kind != Duel || g.Status != Open {
		panic("game " + strconv.Itoa(id) + " is not an open duel")
	}
	if caller == g.White {
		panic("you cannot join your own duel")
	}
	commit = mustHex(commit, "commit")
	first = mustHex(first, "first")
	if hashHex(first) != commit {
		panic("sha256(first) does not match commit")
	}
	g.Black = caller
	g.Tip[1] = first
	g.Revealed[1] = 1
	g.Status = Playing
	g.ToMove = bg.White
	g.Updated = time.Now()
	addGame(caller, g.ID)
	chain.Emit("JoinDuel", "game", strconv.Itoa(g.ID), "black", caller.String())
}

// CancelDuel closes your open duel before anyone joins.
func CancelDuel(cur realm, id int) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Kind != Duel || g.Status != Open || caller != g.White {
		panic("only the creator can cancel an open duel")
	}
	g.Status = Cancelled
	g.Updated = time.Now()
}

// Move plays your turn in a duel. reveal is the next link of your hash chain
// (sha256(reveal) must equal your last link on the board); it fixes your dice
// together with your opponent's last link. moves is your play in standard
// notation, empty when no checker can move.
func Move(cur realm, id int, reveal, moves string) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Kind != Duel || g.Status != Playing {
		panic("game " + strconv.Itoa(id) + " is not a duel in play")
	}
	if caller != seat(g, g.ToMove) {
		panic("it is " + g.ToMove.String() + "'s turn")
	}
	reveal = strings.ToLower(strings.TrimSpace(reveal))
	d1, d2, err := DuelDice(g, reveal)
	if err != "" {
		panic(err)
	}
	s := sideIndex(g.ToMove)
	g.Tip[s] = reveal
	g.Revealed[s]++
	g.D1, g.D2 = d1, d2
	playTurn(g, g.ToMove, moves)
	if g.Status == Playing {
		g.ToMove = g.ToMove.Opponent()
		g.D1, g.D2 = 0, 0
	}
	g.Updated = time.Now()
	chain.Emit("Move", "game", strconv.Itoa(g.ID), "turns", strconv.Itoa(len(g.Turns)))
}

// DuelDice checks reveal against the side to move and returns the dice it
// gives: sha256 of the game, the turn number, reveal and the opponent's last
// link. The opponent's link was public before, but reveal was not, so neither
// player can steer or foresee the other's roll.
func DuelDice(g *Game, reveal string) (int, int, string) {
	if len(reveal) != 64 || !isHex(reveal) {
		return 0, 0, "reveal must be 64 hex characters"
	}
	reveal = strings.ToLower(reveal)
	s := sideIndex(g.ToMove)
	if hashHex(reveal) != g.Tip[s] {
		return 0, 0, "sha256(reveal) does not match your last link"
	}
	seed := duelLabel + strconv.Itoa(g.ID) + "/" + strconv.Itoa(len(g.Turns)) + "/" + reveal + "/" + g.Tip[1-s]
	d1, d2 := bg.RollFrom([]byte(seed))
	return d1, d2, ""
}

// ClaimTimeout wins a duel whose opponent let the move clock run out. A late
// move is still accepted as long as nobody has claimed the game.
func ClaimTimeout(cur realm, id int) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Kind != Duel || g.Status != Playing {
		panic("game " + strconv.Itoa(id) + " is not a duel in play")
	}
	waiting := g.ToMove.Opponent()
	if caller != seat(g, waiting) {
		panic("only the player waiting for a move can claim it")
	}
	if !timedOut(g) {
		panic("the move clock has not run out yet")
	}
	finish(g, waiting, bg.Single, "timeout")
}

// Resign gives the game to your opponent. In practice games the house wins.
func Resign(cur realm, id int) {
	caller := cur.Previous().Address()
	g := mustGame(id)
	if g.Status != Playing {
		panic("game " + strconv.Itoa(id) + " is not in play")
	}
	var loser bg.Color
	switch caller {
	case g.White:
		loser = bg.White
	case g.Black:
		loser = bg.Black
	default:
		panic("you are not playing this game")
	}
	finish(g, loser.Opponent(), bg.Single, "resigned")
}

// ---- shared game logic --------------------------------------------------------

func newGame(k Kind, white address) *Game {
	now := time.Now()
	g := &Game{
		ID:      int(gameIDs.Next()),
		Kind:    k,
		Status:  Open,
		White:   white,
		Pos:     bg.NewPosition(),
		ToMove:  bg.White,
		Created: now,
		Updated: now,
	}
	games.Set(gameKey(g.ID), g)
	addGame(white, g.ID)
	return g
}

// playTurn checks and applies moves for c with the dice already on g.
func playTurn(g *Game, c bg.Color, moves string) {
	parsed, err := bg.Parse(moves)
	if err != nil {
		panic(err.Error())
	}
	play, err := bg.ApplyPlay(g.Pos, c, g.D1, g.D2, parsed)
	if err != nil {
		panic(err.Error() + " (dice " + strconv.Itoa(g.D1) + "-" + strconv.Itoa(g.D2) + ")")
	}
	record(g, c, play)
}

// record appends a played turn and ends the game if c has won.
func record(g *Game, c bg.Color, play bg.Play) {
	g.Turns = append(g.Turns, Turn{
		Color:  c,
		D1:     g.D1,
		D2:     g.D2,
		Moves:  bg.Format(play.Moves),
		Height: runtimeHeight(),
	})
	g.Pos = play.Result
	if g.Pos.Winner() == c {
		finish(g, c, g.Pos.ResultFor(c), "bore off")
	}
}

func finish(g *Game, winner bg.Color, points int, how string) {
	g.Status = Finished
	g.Winner = winner
	g.Points = points
	g.How = how
	g.D1, g.D2 = 0, 0
	g.Updated = time.Now()
	if g.Kind == Practice {
		p := mustPlayer(g.White)
		if winner == bg.White {
			p.HouseWins++
			houseLoses++
		} else {
			p.HouseLosses++
			houseWins++
		}
	} else {
		w := mustPlayer(seat(g, winner))
		l := mustPlayer(seat(g, winner.Opponent()))
		g.EloDelta = eloGain(w.Rating, l.Rating)
		w.Rating += g.EloDelta
		l.Rating -= g.EloDelta
		w.Wins++
		l.Losses++
	}
	chain.Emit("GameOver", "game", strconv.Itoa(g.ID), "winner", winner.String(), "points", strconv.Itoa(points), "how", how)
}

// eloGain is the rating the winner takes from the loser (K = 32).
func eloGain(winner, loser int) int {
	expected := 1 / (1 + math.Pow(10, float64(loser-winner)/400))
	gain := int(math.Round(eloK * (1 - expected)))
	if gain < 1 {
		gain = 1
	}
	return gain
}

func runtimeHeight() int64 { return runtime.ChainHeight() }

func timedOut(g *Game) bool {
	return g.Kind == Duel && g.Status == Playing && time.Now().Sub(g.Updated) > g.MoveLimit
}

func seat(g *Game, c bg.Color) address {
	if c == bg.White {
		return g.White
	}
	return g.Black
}

func sideIndex(c bg.Color) int {
	if c == bg.White {
		return 0
	}
	return 1
}

// ---- storage helpers ----------------------------------------------------------

func gameKey(id int) string { return seqid.ID(id).String() }

func getGame(id int) *Game {
	v := games.Get(gameKey(id))
	if v == nil {
		return nil
	}
	return v.(*Game)
}

func mustGame(id int) *Game {
	g := getGame(id)
	if g == nil {
		panic("no game " + strconv.Itoa(id))
	}
	return g
}

func getPlayer(a address) *Player {
	v := players.Get(a.String())
	if v == nil {
		return nil
	}
	return v.(*Player)
}

func mustPlayer(a address) *Player {
	p := getPlayer(a)
	if p == nil {
		p = &Player{Addr: a, Rating: startRating}
		players.Set(a.String(), p)
	}
	return p
}

func addGame(a address, id int) {
	p := mustPlayer(a)
	p.Games = append(p.Games, id)
}

func mustHex(s, name string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	if len(s) != 64 || !isHex(s) {
		panic(name + " must be 64 hex characters (a sha256 hash)")
	}
	return s
}

func isHex(s string) bool {
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f' || r >= 'A' && r <= 'F') {
			return false
		}
	}
	return true
}

// hashHex returns sha256 of the bytes that hex string h encodes, as hex.
func hashHex(h string) string {
	b, err := hex.DecodeString(h)
	if err != nil {
		panic("bad hex")
	}
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
}
