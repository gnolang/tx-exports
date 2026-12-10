// Package refract is an on-chain light-bending puzzle game.
//
// Players turn mirrors and lanterns, place half-mirrors and route coloured
// light until every crystal glows with exactly the colour it asks for. The
// realm verifies each solution with the beam rules engine, prices it in
// moves, keeps a record and a leaderboard for every puzzle, and lets anyone
// publish a new puzzle as long as they prove it can be solved.
//
// Play it with a browser at https://refract-puzzles.netlify.app or right here in gnoweb.
package refract

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/g18jvcg2d45s8u4xhp4p33fphvz3wm73gx3vyx3j/beam"
)

// Admin can hide abusive puzzles from listings. It cannot touch scores.
const admin address = "g18jvcg2d45s8u4xhp4p33fphvz3wm73gx3vyx3j"

const (
	maxNameLen      = 32
	maxPuzzlesTotal = 5000
)

// Puzzle is one published level.
type Puzzle struct {
	ID       int
	Name     string
	Creator  address
	Level    string
	Par      int // cost of the creator's own solution
	Record   int // cheapest solution submitted so far
	Holder   address
	Solvers  int
	Attempts int
	Height   int64
	Hidden   bool
	solves   *avl.Tree // address -> *Solve
}

// Solve is a player's best result on one puzzle.
type Solve struct {
	Player address
	Cost   int
	Stars  int
	Height int64
}

// Player aggregates one address's progress.
type Player struct {
	Addr     address
	Stars    int
	Solved   int
	Records  int // puzzle records this player currently holds
	Created  int
	Fans     int // unique solvers of this player's puzzles
	LastSeen int64
}

var (
	puzzles []*Puzzle
	players = avl.NewTree() // address -> *Player
)

func init() {
	for _, s := range seedPuzzles {
		if _, err := publish(admin, s.name, s.level, s.solution); err != nil {
			panic("seed " + s.name + ": " + err.Error())
		}
	}
}

func player(addr address) *Player {
	if v := players.Get(addr.String()); v != nil {
		return v.(*Player)
	}
	p := &Player{Addr: addr}
	players.Set(addr.String(), p)
	return p
}

// stars: 3 at or under par, 2 within two moves of par, 1 otherwise.
func starsFor(cost, par int) int {
	switch {
	case cost <= par:
		return 3
	case cost <= par+2:
		return 2
	}
	return 1
}

func validName(name string) error {
	name = strings.TrimSpace(name)
	if len(name) < 2 || len(name) > maxNameLen {
		return errors.New("name must be 2 to 32 characters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ' || c == '-' || c == '\'' || c == '!' || c == '?' || c == '.'
		if !ok {
			return errors.New("name may use letters, digits, spaces and - ' ! ? .")
		}
	}
	return nil
}

func publish(creator address, name, level, solution string) (*Puzzle, error) {
	if len(puzzles) >= maxPuzzlesTotal {
		return nil, errors.New("the puzzle shelf is full")
	}
	if err := validName(name); err != nil {
		return nil, err
	}
	l, err := beam.Parse(level)
	if err != nil {
		return nil, err
	}
	if beam.Trace(l, l.Pieces).Solved {
		return nil, errors.New("the puzzle is already solved before any move")
	}
	cost, err := beam.Verify(l, solution)
	if err != nil {
		return nil, errors.New("your solution does not work: " + err.Error())
	}
	if cost == 0 {
		return nil, errors.New("a puzzle needs at least one move")
	}
	p := &Puzzle{
		ID:      len(puzzles) + 1,
		Name:    strings.TrimSpace(name),
		Creator: creator,
		Level:   l.Encode(),
		Par:     cost,
		Record:  cost,
		Holder:  creator,
		Height:  runtime.ChainHeight(),
		solves:  avl.NewTree(),
	}
	puzzles = append(puzzles, p)
	player(creator).Created++
	return p, nil
}

func getPuzzle(id int) (*Puzzle, error) {
	if id < 1 || id > len(puzzles) {
		return nil, errors.New("no such puzzle: " + strconv.Itoa(id))
	}
	return puzzles[id-1], nil
}

// Submit checks a solution for puzzle id and records the result.
// The solution describes the final board (see the beam package docs).
func Submit(cur realm, id int, solution string) string {
	caller := cur.Previous().Address()
	p, err := getPuzzle(id)
	if err != nil {
		panic(err)
	}
	l, err := beam.Parse(p.Level)
	if err != nil {
		panic(err)
	}
	p.Attempts++
	cost, err := beam.Verify(l, solution)
	if err != nil {
		panic(err)
	}
	h := runtime.ChainHeight()
	stars := starsFor(cost, p.Par)
	pl := player(caller)
	pl.LastSeen = h
	msg := "Solved " + p.Name + " in " + strconv.Itoa(cost) + " moves (par " + strconv.Itoa(p.Par) + ")."

	prev := p.solves.Get(caller.String())
	had := prev != nil
	if !had {
		p.Solvers++
		pl.Solved++
		pl.Stars += stars
		if caller != p.Creator {
			player(p.Creator).Fans++
		}
		p.solves.Set(caller.String(), &Solve{Player: caller, Cost: cost, Stars: stars, Height: h})
	} else {
		s := prev.(*Solve)
		if cost < s.Cost {
			pl.Stars += stars - s.Stars
			s.Cost, s.Stars, s.Height = cost, stars, h
		}
	}
	if cost < p.Record {
		if p.Holder != caller {
			if old := player(p.Holder); old.Records > 0 {
				old.Records--
			}
			pl.Records++
		}
		p.Record = cost
		p.Holder = caller
		msg += " New record!"
		chain.Emit("Record", "puzzle", strconv.Itoa(id), "cost", strconv.Itoa(cost))
	}
	chain.Emit("Solved", "puzzle", strconv.Itoa(id), "player", caller.String(), "cost", strconv.Itoa(cost), "stars", strconv.Itoa(stars))
	return msg
}

// CreatePuzzle publishes a new puzzle. The solution proves it can be solved
// and its cost becomes the puzzle's par. Returns the new puzzle's id.
func CreatePuzzle(cur realm, name, level, solution string) int {
	caller := cur.Previous().Address()
	p, err := publish(caller, name, level, solution)
	if err != nil {
		panic(err)
	}
	player(caller).LastSeen = p.Height
	chain.Emit("PuzzleCreated", "puzzle", strconv.Itoa(p.ID), "creator", caller.String())
	return p.ID
}

// SetHidden lets the admin take an abusive puzzle off the listings.
func SetHidden(cur realm, id int, hidden bool) {
	if cur.Previous().Address() != admin {
		panic("only the admin can hide puzzles")
	}
	p, err := getPuzzle(id)
	if err != nil {
		panic(err)
	}
	p.Hidden = hidden
}

// Check reports the cost of a solution without recording anything.
func Check(id int, solution string) string {
	p, err := getPuzzle(id)
	if err != nil {
		return "error: " + err.Error()
	}
	l, _ := beam.Parse(p.Level)
	cost, err := beam.Verify(l, solution)
	if err != nil {
		return "error: " + err.Error()
	}
	return "ok: " + strconv.Itoa(cost) + " moves, " + strconv.Itoa(starsFor(cost, p.Par)) + " stars"
}

// PuzzleCount is the number of puzzles published.
func PuzzleCount() int { return len(puzzles) }

// dailyID picks the puzzle of the day from the block time, cycling through visible puzzles.
func dailyID() int {
	visible := []int{}
	for _, p := range puzzles {
		if !p.Hidden {
			visible = append(visible, p.ID)
		}
	}
	if len(visible) == 0 {
		return 0
	}
	day := time.Now().Unix() / 86400
	return visible[int(day%int64(len(visible)))]
}
