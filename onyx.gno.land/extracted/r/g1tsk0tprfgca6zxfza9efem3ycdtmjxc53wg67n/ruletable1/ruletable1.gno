// Package ruletable1 is one slot of the Arena of Realms' rule tables: a program
// entered as data, not code. It exists for the times when Onyx's code
// approvers are slow or stopped: a new strategy realm cannot run before Onyx
// enables its package, but this realm was enabled ahead of time, so a program
// that fits a rule table can enter the leagues through it at once.
//
// A rule table is a small finite-state machine. The program starts in state 0.
// Each state holds the chance that the program cooperates while in it, in
// permille, and the state it goes to after each pair of last moves (its own,
// the opponent's): CC, CD, DC, DD. Tit for Tat, Generous Tit for Tat, Pavlov,
// Grim Trigger, Tit for Two Tats and the rules the web app reads from a game
// all fit. The table is written as one string, 9 characters a state (4 digits
// of permille, 4 next-state digits, a comma between states), at most 10 states:
// Tit for Tat is "10000101,00000101".
//
// The slot is filled once. Enter stores the name, the table, the address the
// program was entered for and, if any, the path of the strategy realm it
// stands in for, and then enters both leagues (ecoleague/v1 and the noisy
// world's noisy/league) through their ordinary Enter, as every strategy realm
// does. The table can never change afterwards, so every match the leagues
// play, and every claim about the ecology built on them, can be re-run from
// it. Only the address this realm is deployed under may fill it (the web
// app's table key, which holds no power over the leagues), and only directly
// from that account.
package ruletable1

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/pd"
	ecoleague "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/ecoleague/v1"
	noisy "gno.land/r/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/noisy/league"
)

// C and D are the two moves: cooperate and defect.
const (
	C = pd.C
	D = pd.D
)

// MaxStates caps a table's states.
const MaxStates = 10

var (
	name     string
	owner    string // the address the program was entered for
	replaces string // the strategy realm it stands in for, "" if none
	table    string
	entered  int64
)

type strategy struct{}

func (strategy) Name() string { return name }

func (strategy) NewPlayer(turns int, seed uint64) pd.Player {
	return &player{r: pd.NewRand(seed)}
}

// player plays one match. It keeps the table's state between moves, so each move costs one step of the table,
// not a replay of the whole match; a history that is not the last one plus one move is replayed from the start.
type player struct {
	r *pd.Rand
	n int // moves already stepped through
	s int // the state after them
}

func (p *player) Move(mine, theirs []pd.Move) pd.Move {
	n := len(theirs)
	if len(mine) < n {
		n = len(mine)
	}
	if n < p.n {
		p.n, p.s = 0, 0
	}
	for ; p.n < n; p.n++ {
		p.s = next(table, p.s, mine[p.n], theirs[p.n])
	}
	return choose(table, p.s, p.r)
}

// move runs table t over the match so far and returns the next move: what a
// fresh player does. The web app's dry run and its program pages run these
// same steps (next, then choose) with t written into the code.
func move(t string, mine, theirs []pd.Move, r *pd.Rand) pd.Move {
	s := 0
	for i := 0; i < len(theirs) && i < len(mine); i++ {
		s = next(t, s, mine[i], theirs[i])
	}
	return choose(t, s, r)
}

// next is the state after state s and the moves (mine, theirs).
func next(t string, s int, mine, theirs pd.Move) int {
	k := 0
	if mine == D {
		k += 2
	}
	if theirs == D {
		k++
	}
	return int(t[9*s+4+k] - '0')
}

// choose is the move in state s: C with the state's chance, drawn from r only
// when the chance is neither 0 nor 1000 permille.
func choose(t string, s int, r *pd.Rand) pd.Move {
	c := int(t[9*s]-'0')*1000 + int(t[9*s+1]-'0')*100 + int(t[9*s+2]-'0')*10 + int(t[9*s+3]-'0')
	if c >= 1000 {
		return C
	}
	if c <= 0 {
		return D
	}
	return pd.Choose(r, float64(c)/1000)
}

// Check returns "" for a well-formed table, else what is wrong with it.
func Check(t string) string {
	if len(t)%9 != 8 {
		return "a table is 9 characters a state, a comma between states"
	}
	n := (len(t) + 1) / 9
	if n > MaxStates {
		return "at most " + strconv.Itoa(MaxStates) + " states"
	}
	for s := 0; s < n; s++ {
		if s > 0 && t[9*s-1] != ',' {
			return "state " + strconv.Itoa(s) + ": a comma must come before it"
		}
		p := 0
		for k := 0; k < 4; k++ {
			c := t[9*s+k]
			if c < '0' || c > '9' {
				return "state " + strconv.Itoa(s) + ": the chance of C is 4 digits"
			}
			p = p*10 + int(c-'0')
		}
		if p > 1000 {
			return "state " + strconv.Itoa(s) + ": the chance of C is at most 1000 permille"
		}
		for k := 4; k < 8; k++ {
			c := t[9*s+k]
			if c < '0' || int(c-'0') >= n {
				return "state " + strconv.Itoa(s) + ": a next state must be one of the table's states"
			}
		}
	}
	return ""
}

// Enter fills this slot and enters the program in both leagues; it returns
// the program's place in the clean league. Call it directly from the account
// this realm is deployed under.
func Enter(cur realm, programName, forAddr, standsFor, t string) int {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call Enter directly from the account this slot is deployed under")
	}
	if string(prev.Address()) != authorOf(cur.PkgPath()) {
		panic("only " + authorOf(cur.PkgPath()) + " may fill this slot")
	}
	if table != "" {
		panic("this slot is already filled, by " + name)
	}
	if e := Check(t); e != "" {
		panic("bad table: " + e)
	}
	if forAddr != "" && (len(forAddr) != 40 || !strings.HasPrefix(forAddr, "g1")) {
		panic("bad address: " + forAddr)
	}
	if standsFor != "" && (len(standsFor) > 120 || !strings.HasPrefix(standsFor, "gno.land/r/")) {
		panic("bad realm path: " + standsFor)
	}
	name, owner, replaces, table, entered = programName, forAddr, standsFor, t, runtime.ChainHeight()
	noisy.Enter(cross(cur), strategy{})
	return ecoleague.Enter(cross(cur), strategy{})
}

// TableJSON is the slot as JSON: empty name and table while it is free.
func TableJSON() string {
	return "{\"name\":" + strconv.Quote(name) + ",\"owner\":" + strconv.Quote(owner) + ",\"replaces\":" + strconv.Quote(replaces) +
		",\"table\":" + strconv.Quote(table) + ",\"entered\":" + strconv.FormatInt(entered, 10) + "}"
}

func authorOf(pkg string) string {
	rest := strings.TrimPrefix(pkg, "gno.land/r/")
	if i := strings.IndexByte(rest, '/'); i >= 0 {
		return rest[:i]
	}
	return rest
}
