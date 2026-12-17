// Package trails is the shared library of Realm Rumble, a game where the
// players are programs. It holds the bot interface, the Trails game engine,
// helpers for bot authors, a no-code tunable strategy, Elo maths and replay
// encoding. Import it to write a bot:
//
//	import "gno.land/p/g13lyxkm24zf875kuczhv4z45smvmp8me7v3cdg3/trails"
//
//	type Bot struct{}
//
//	func (Bot) Move(v *trails.View) trails.Dir { ... }
//
// Trails is a two-player light-cycle game. Both bots move at the same time,
// each leaving a wall behind its head. A bot that drives into a wall, either
// trail or off the board crashes. The last bot moving wins; if both crash on
// the same turn, or the turn limit is reached, the match is a draw.
package trails

// Dir is a move direction.
type Dir int

const (
	Up Dir = iota
	Right
	Down
	Left
)

// Dirs lists every direction, in a fixed order.
var Dirs = [4]Dir{Up, Right, Down, Left}

// Delta returns the x and y step for a direction.
func (d Dir) Delta() (int, int) {
	switch d {
	case Up:
		return 0, -1
	case Right:
		return 1, 0
	case Down:
		return 0, 1
	case Left:
		return -1, 0
	}
	return 0, 0
}

// String returns the direction's name.
func (d Dir) String() string {
	switch d {
	case Up:
		return "up"
	case Right:
		return "right"
	case Down:
		return "down"
	case Left:
		return "left"
	}
	return "?"
}

// Cell values seen by a bot through a View.
const (
	Empty  = 0
	Mine   = 1 // my trail, including my head
	Theirs = 2 // the opponent's trail, including their head
	Wall   = 3 // a wall, or outside the board
)

// Bot is what a player realm implements. Move is called once per turn and
// must return a direction quickly: a bot that panics or burns too much gas
// loses on timeout. Move runs with the bot realm's own storage, so a bot may
// keep memory between turns, but it can never change the arena's state.
type Bot interface {
	Move(v *View) Dir
}

// Board sizes and limits.
const (
	Width    = 11
	Height   = 11
	MaxTurns = 60
)

// Outcome of a game.
const (
	Running = iota
	WinA
	WinB
	Draw
)

// Game is the full state of one Trails match. Cells hold 0 (empty), 1 (A's
// trail), 2 (B's trail) or 3 (wall).
type Game struct {
	Cells  [Width * Height]int
	Pos    [2][2]int // Pos[side] = {x, y}
	Turn    int
	Result  int
	Seed    uint64
	Heading [2]Dir // the direction each side last moved in
}

// NewGame builds the starting position for a seed. Starts and walls are
// point-symmetric, so neither side has an advantage.
func NewGame(seed uint64) *Game {
	g := &Game{Seed: seed}
	r := seed
	next := func() uint64 {
		r ^= r << 13
		r ^= r >> 7
		r ^= r << 17
		return r
	}
	if r == 0 {
		r = 0x9e3779b97f4a7c15
	}
	y := 2 + int(next()%uint64(Height-4))
	g.Pos[0] = [2]int{1, y}
	g.Pos[1] = [2]int{Width - 2, Height - 1 - y}
	g.Heading = [2]Dir{Right, Left} // both start facing the centre
	g.set(1, y, 1)
	g.set(Width-2, Height-1-y, 2)
	// a few mirrored wall blocks in the middle area
	walls := int(next() % 4)
	for i := 0; i < walls; i++ {
		wx := 3 + int(next()%uint64(Width-6))
		wy := int(next() % uint64(Height))
		if g.at(wx, wy) == 0 && g.at(Width-1-wx, Height-1-wy) == 0 &&
			!(wx == Width-1-wx && wy == Height-1-wy) {
			g.set(wx, wy, 3)
			g.set(Width-1-wx, Height-1-wy, 3)
		}
	}
	return g
}

func (g *Game) at(x, y int) int {
	if x < 0 || y < 0 || x >= Width || y >= Height {
		return Wall
	}
	return g.Cells[y*Width+x]
}

func (g *Game) set(x, y, v int) { g.Cells[y*Width+x] = v }

// At returns the raw cell value at x, y (3 outside the board).
func (g *Game) At(x, y int) int { return g.at(x, y) }

// Over reports whether the game has finished.
func (g *Game) Over() bool { return g.Result != Running }

// Apply plays one turn with both sides' moves. A move value outside 0..3
// counts as a crash for that side.
func (g *Game) Apply(a, b Dir) {
	if g.Over() {
		panic("game is over")
	}
	var nx, ny [2]int
	var crash [2]bool
	moves := [2]Dir{a, b}
	for s := 0; s < 2; s++ {
		if moves[s] < Up || moves[s] > Left {
			crash[s] = true
			continue
		}
		dx, dy := moves[s].Delta()
		nx[s], ny[s] = g.Pos[s][0]+dx, g.Pos[s][1]+dy
		if g.at(nx[s], ny[s]) != Empty {
			crash[s] = true
		}
	}
	// both heads entering the same cell
	if !crash[0] && !crash[1] && nx[0] == nx[1] && ny[0] == ny[1] {
		crash[0], crash[1] = true, true
	}
	for s := 0; s < 2; s++ {
		if !crash[s] {
			g.set(nx[s], ny[s], s+1)
			g.Pos[s] = [2]int{nx[s], ny[s]}
			g.Heading[s] = moves[s]
		}
	}
	g.Turn++
	switch {
	case crash[0] && crash[1]:
		g.Result = Draw
	case crash[0]:
		g.Result = WinB
	case crash[1]:
		g.Result = WinA
	case g.Turn >= MaxTurns:
		g.Result = Draw
	}
}

// ViewFor returns the game as seen by one side (0 = A, 1 = B).
func (g *Game) ViewFor(side int) *View {
	return &View{g: g, side: side}
}

// View is a bot's read-only window onto the game. Cell values are relative:
// Mine is always the bot's own trail and Theirs the opponent's.
type View struct {
	g    *Game
	side int
}

// At returns Empty, Mine, Theirs or Wall for x, y. Outside the board is Wall.
func (v *View) At(x, y int) int {
	c := v.g.at(x, y)
	if c == 1 || c == 2 {
		if c-1 == v.side {
			return Mine
		}
		return Theirs
	}
	return c
}

// Free reports whether x, y is empty.
func (v *View) Free(x, y int) bool { return v.g.at(x, y) == Empty }

// Me returns the bot's head position.
func (v *View) Me() (int, int) { return v.g.Pos[v.side][0], v.g.Pos[v.side][1] }

// Them returns the opponent's head position.
func (v *View) Them() (int, int) { return v.g.Pos[1-v.side][0], v.g.Pos[1-v.side][1] }

// Heading returns the direction the bot moved in last (at the start of a
// match, the direction facing the centre of the board).
func (v *View) Heading() Dir { return v.g.Heading[v.side] }

// Turn returns the number of turns already played.
func (v *View) Turn() int { return v.g.Turn }

// Seed returns the match seed, for bots that want deterministic randomness.
func (v *View) Seed() uint64 { return v.g.Seed }

// Grid returns a copy of the board from this bot's point of view: each cell
// is Empty, Mine, Theirs or Wall, at index y*Width+x. Reading a local Grid is
// much cheaper in gas than calling At for every cell.
func (v *View) Grid() Grid {
	var gr Grid
	me := v.side + 1
	for i, c := range v.g.Cells {
		switch {
		case c == 0:
		case c == 3:
			gr[i] = Wall
		case c == me:
			gr[i] = Mine
		default:
			gr[i] = Theirs
		}
	}
	return gr
}

// Grid is a bot's private copy of the board. See View.Grid.
type Grid [Width * Height]int

// Free reports whether x, y is on the board and empty.
func (gr *Grid) Free(x, y int) bool {
	return x >= 0 && y >= 0 && x < Width && y < Height && gr[y*Width+x] == Empty
}

// Size returns the board width and height.
func (v *View) Size() (int, int) { return Width, Height }
