package sente

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	goban "gno.land/p/g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer/goban/v0"
)

// The deployer (namespace owner) curates puzzles and the club notice.
const admin = address("g1uz2yjct5mm4p2tjq2pckn48h59lr5m28anmfer")

// A puzzle is a 9x9 capture problem, Black to play. Lines alternate Black,
// White, Black ... and end with Black capturing a target stone; White's moves
// are the realm's replies.
type puzzle struct {
	id                   int
	title, goal          string
	black, white, target [][2]int
	lines                [][]string
	solvers              int
}

const (
	attemptOpen = iota
	attemptSolved
	attemptFailed
)

type attempt struct {
	g      *goban.Game
	played []string // Black's moves so far
	state  int
}

var (
	puzzles  = avl.NewTree() // key(id) -> *puzzle
	attempts = avl.NewTree() // key(id) + "/" + address -> *attempt
)

// Built-in set. Format: title|goal|black stones|white stones|targets|lines
// (lines separated by ";", moves by spaces). Every line is replayed and
// checked when the puzzle is added.
var builtin = []string{
	"First capture|Capture the marked white stone.|D5 F5 E6|E5|E5|E4",
	"Double atari|Capture one of the two marked stones.|C5 B4 E5 F4|C4 E4|C4 E4|D4 C3 E3",
	"Ladder|Chase the marked stone to the edge and capture it.|E5 F6 G6|F5|F5|" +
		"F4 G5 H5 G4 G3 H4 J4 H3 H2 J3 J2;F4 G5 H5 G4 G3 H4 H3 J4 J5 J3 J2;F4 G5 H5 G4 G3 H4 H3 J4 J3 J5 J6",
	"Snapback|Capture the marked stones. Sometimes you must give before you take.|A3 B3 C3 D3 C2|A2 B2 C1 D2|A2 B2|B1 A1 B1",
	"Net|Capture the marked stone. Chasing it from behind will not work.|E4 C5 F5 F6|E5|E5|D6 E6 E7 D5 D4",
}

func init() {
	for _, s := range builtin {
		addPuzzle(s)
	}
}

// AddPuzzle adds a puzzle in the builtin format. Only the curator may call it.
func AddPuzzle(cur realm, spec string) int {
	if cur.Previous().Address() != admin {
		panic("only the curator can add puzzles")
	}
	return addPuzzle(spec)
}

// SolvePuzzle plays your move in puzzle puzzleID ("E4", or "restart"). The realm
// answers in the same transaction. A finished attempt restarts on your next move.
func SolvePuzzle(cur realm, puzzleID int, vertex string) string {
	caller := cur.Previous().Address()
	pz := mustPuzzle(puzzleID)
	akey := key(puzzleID) + "/" + caller.String()
	a, _ := attempts.Get(akey).(*attempt)
	v := strings.ToUpper(strings.TrimSpace(vertex))
	page := " Your board: " + strings.TrimPrefix(cur.PkgPath(), "gno.land") + ":puzzle/" + strconv.Itoa(puzzleID) + "/" + caller.String()
	if a == nil || a.state != attemptOpen || v == "RESTART" {
		a = &attempt{g: pz.start()}
		attempts.Set(akey, a)
		if v == "RESTART" {
			return "Puzzle " + strconv.Itoa(puzzleID) + " restarted." + page
		}
	}
	x, y, pass, err := goban.ParseVertex(v, 9)
	if err != nil || pass {
		panic("play a point such as E4 (or restart)")
	}
	if _, err := a.g.Play(x, y); err != nil {
		panic(err.Error())
	}
	a.played = append(a.played, goban.Vertex(x, y, 9))
	if pz.captured(a.g) {
		a.state = attemptSolved
		p := getPlayer(caller)
		if !p.solved[puzzleID] {
			p.solved[puzzleID] = true
			pz.solvers++
		}
		return "Solved! " + pz.title + " is yours." + page
	}
	reply := pz.reply(a.played)
	if reply == "" {
		a.state = attemptFailed
		return "Not this time: White escapes after " + a.played[len(a.played)-1] + ". Your next move starts a fresh attempt." + page
	}
	rx, ry, _, _ := goban.ParseVertex(reply, 9)
	if _, err := a.g.Play(rx, ry); err != nil { // cannot happen: lines are replayed in addPuzzle
		panic("puzzle reply failed: " + err.Error())
	}
	return "White answers " + reply + ". Your move." + page
}

func mustPuzzle(id int) *puzzle {
	pz, ok := puzzles.Get(key(id)).(*puzzle)
	if !ok {
		panic("no puzzle " + strconv.Itoa(id))
	}
	return pz
}

func addPuzzle(spec string) int {
	f := strings.Split(spec, "|")
	if len(f) != 6 {
		panic("puzzle spec needs 6 fields: title|goal|black|white|targets|lines")
	}
	pz := &puzzle{id: puzzles.Size() + 1, title: f[0], goal: f[1], black: points(f[2]), white: points(f[3]), target: points(f[4])}
	for _, l := range strings.Split(f[5], ";") {
		pz.lines = append(pz.lines, strings.Fields(strings.ToUpper(l)))
	}
	start := pz.start() // panics on overlapping stones
	for _, t := range pz.target {
		if start.At(t[0], t[1]) != goban.White {
			panic("every target must be a white stone")
		}
	}
	if pz.captured(start) || len(pz.target) == 0 {
		panic("the puzzle is already solved")
	}
	for _, line := range pz.lines {
		g := pz.start()
		if len(line)%2 == 0 {
			panic("a line must end with Black's capture: " + strings.Join(line, " "))
		}
		for i, mv := range line {
			x, y, pass, err := goban.ParseVertex(mv, 9)
			if err != nil || pass {
				panic("bad move " + mv)
			}
			if _, err := g.Play(x, y); err != nil {
				panic("illegal move " + mv + " in line " + strings.Join(line, " "))
			}
			if pz.captured(g) != (i == len(line)-1) {
				panic("line must capture exactly at its last move: " + strings.Join(line, " "))
			}
		}
	}
	// reply matches Black's moves only, so lines that agree on Black's moves
	// must agree on White's replies, or a reply could land on an occupied point.
	for i, a := range pz.lines {
		for _, b := range pz.lines[i+1:] {
			for k := 1; k < len(a) && k < len(b) && a[k-1] == b[k-1]; k += 2 {
				if a[k] != b[k] {
					panic("lines with the same Black moves need the same White reply: " + strings.Join(a, " ") + " / " + strings.Join(b, " "))
				}
			}
		}
	}
	puzzles.Set(key(pz.id), pz)
	return pz.id
}

func points(list string) [][2]int {
	out := [][2]int{}
	for _, v := range strings.Fields(list) {
		x, y, pass, err := goban.ParseVertex(v, 9)
		if err != nil || pass {
			panic("bad point " + v)
		}
		out = append(out, [2]int{x, y})
	}
	return out
}

func (pz *puzzle) start() *goban.Game {
	g, _ := goban.NewGame(9, 0)
	for _, s := range pz.black {
		if err := g.Setup(s[0], s[1], goban.Black); err != nil {
			panic(err.Error())
		}
	}
	for _, s := range pz.white {
		if err := g.Setup(s[0], s[1], goban.White); err != nil {
			panic(err.Error())
		}
	}
	return g
}

func (pz *puzzle) captured(g *goban.Game) bool {
	for _, t := range pz.target {
		if g.At(t[0], t[1]) != goban.White {
			return true
		}
	}
	return false
}

// reply finds White's answer after Black's moves `played`, or "" if no line continues.
func (pz *puzzle) reply(played []string) string {
	next := 2*len(played) - 1
	for _, line := range pz.lines {
		if next >= len(line) {
			continue
		}
		match := true
		for i, mv := range played {
			if line[2*i] != mv {
				match = false
				break
			}
		}
		if match {
			return line[next]
		}
	}
	return ""
}
