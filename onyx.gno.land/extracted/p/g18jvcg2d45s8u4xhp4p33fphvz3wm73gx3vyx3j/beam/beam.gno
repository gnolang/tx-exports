// Package beam is the rules engine of Refract, a light-bending puzzle game.
//
// It parses compact level strings, applies a player's final configuration,
// prices it in moves, and traces every beam to decide whether all crystals
// receive exactly the colour they want. It is pure and deterministic, so the
// same code judges every solution on-chain.
//
// Grid: x grows east, y grows south. Directions: 0=N 1=E 2=S 3=W.
//
// Level string (version 1):
//
//	v1;W;H;TILES;PIECES;INV
//
//   - TILES is W*H characters, row by row: '.' floor, '#' rock (blocks light),
//     '~' open water (light passes over it, nothing can stand on it).
//   - PIECES is a comma-separated list. Every token starts with a kind letter,
//     then x and y as one base-36 digit each, then its attributes, then 'r' if
//     the player may turn it or '-' if it is fixed:
//     S<x><y><colour><dir><r>  lantern (light source)
//     M<x><y><o><r>            mirror, o=0 is '/', o=1 is '\'
//     H<x><y><o><r>            half-mirror: lets light through and reflects it
//     F<x><y><colour>-         coloured glass: keeps only its own colour
//     P<x><y>-                 prism: red turns left, green goes on, blue turns right
//     T<x><y><colour>-         crystal: wants exactly this colour
//     Colours: R G B Y(R+G) C(G+B) M(R+B) W(R+G+B).
//   - INV is the satchel: "m<n>h<n>", mirrors and half-mirrors to place.
//
// Solution string: comma-separated tokens describing the final board.
//
//	r<x><y><v>   turn the piece at x,y to state v (a lantern's direction, a mirror's o)
//	p<x><y><k><o> place a satchel piece of kind k ('m' or 'h') with orientation o
//
// Cost: each quarter turn of a lantern clockwise, each mirror flip, and each
// placement is one move; a placed piece that needs flipping costs one more.
package beam

import (
	"errors"
	"strconv"
	"strings"
)

const (
	MaxSide    = 12
	MaxPieces  = 48
	MaxSources = 6
	MaxTargets = 10
	MaxInv     = 4
)

// Colour bits.
const (
	Red   = 1
	Green = 2
	Blue  = 4
	White = 7
)

var (
	dx = [4]int{0, 1, 0, -1}
	dy = [4]int{-1, 0, 1, 0}
	// mirror[o][d] is the new direction of a beam travelling in direction d.
	mirror = [2][4]int{
		{1, 0, 3, 2}, // '/'
		{3, 2, 1, 0}, // '\'
	}
)

// Piece kinds.
const (
	Source   = 'S'
	Mirror   = 'M'
	Half     = 'H'
	Filter   = 'F'
	Prism    = 'P'
	Target   = 'T'
	maxState = 4
)

// Piece is one object standing on a tile.
type Piece struct {
	Kind   byte
	X, Y   int
	Color  int // bit mask, sources/filters/targets
	State  int // direction for a source, orientation for a mirror or half-mirror
	Turns  bool
	Placed bool
}

// Level is a parsed puzzle.
type Level struct {
	W, H      int
	Tiles     string
	Pieces    []Piece
	InvMirror int
	InvHalf   int
}

// ColorBits maps a colour letter to its bit mask (0 if unknown).
func ColorBits(c byte) int {
	switch c {
	case 'R':
		return Red
	case 'G':
		return Green
	case 'B':
		return Blue
	case 'Y':
		return Red | Green
	case 'C':
		return Green | Blue
	case 'M':
		return Red | Blue
	case 'W':
		return White
	}
	return 0
}

// ColorLetter is the inverse of ColorBits.
func ColorLetter(m int) byte {
	return "?RGYBMCW"[m&7]
}

func digit(c byte) (int, bool) {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0'), true
	case c >= 'a' && c <= 'z':
		return int(c-'a') + 10, true
	}
	return 0, false
}

func digitChar(n int) byte {
	return "0123456789abcdefghijklmnopqrstuvwxyz"[n]
}

// Tile returns the tile at x,y ('#' outside the board).
func (l *Level) Tile(x, y int) byte {
	if x < 0 || y < 0 || x >= l.W || y >= l.H {
		return '#'
	}
	return l.Tiles[y*l.W+x]
}

// PieceAt returns the index of the piece at x,y in ps, or -1.
func PieceAt(ps []Piece, x, y int) int {
	for i := range ps {
		if ps[i].X == x && ps[i].Y == y {
			return i
		}
	}
	return -1
}

// Parse reads and validates a level string.
func Parse(s string) (*Level, error) {
	if len(s) > 1200 {
		return nil, errors.New("level string too long")
	}
	parts := strings.Split(s, ";")
	if len(parts) != 6 || parts[0] != "v1" {
		return nil, errors.New("level must look like v1;W;H;TILES;PIECES;INV")
	}
	w, err1 := strconv.Atoi(parts[1])
	h, err2 := strconv.Atoi(parts[2])
	if err1 != nil || err2 != nil || w < 3 || h < 3 || w > MaxSide || h > MaxSide {
		return nil, errors.New("board must be 3 to 12 tiles on each side")
	}
	tiles := parts[3]
	if len(tiles) != w*h {
		return nil, errors.New("tiles must have W*H characters")
	}
	for i := 0; i < len(tiles); i++ {
		if c := tiles[i]; c != '.' && c != '#' && c != '~' {
			return nil, errors.New("tiles may only use . # ~")
		}
	}
	l := &Level{W: w, H: h, Tiles: tiles}
	if parts[4] != "" {
		for _, tok := range strings.Split(parts[4], ",") {
			p, err := parsePiece(tok)
			if err != nil {
				return nil, err
			}
			if p.X >= w || p.Y >= h {
				return nil, errors.New("piece outside the board: " + tok)
			}
			if l.Tile(p.X, p.Y) != '.' {
				return nil, errors.New("piece must stand on a floor tile: " + tok)
			}
			if PieceAt(l.Pieces, p.X, p.Y) >= 0 {
				return nil, errors.New("two pieces on one tile: " + tok)
			}
			l.Pieces = append(l.Pieces, p)
			if len(l.Pieces) > MaxPieces {
				return nil, errors.New("too many pieces")
			}
		}
	}
	inv := parts[5]
	if len(inv) != 4 || inv[0] != 'm' || inv[2] != 'h' {
		return nil, errors.New("satchel must look like m<n>h<n>")
	}
	m, ok1 := digit(inv[1])
	hh, ok2 := digit(inv[3])
	if !ok1 || !ok2 || m > MaxInv || hh > MaxInv {
		return nil, errors.New("satchel holds at most 4 of each piece")
	}
	l.InvMirror, l.InvHalf = m, hh
	src, tgt := 0, 0
	for _, p := range l.Pieces {
		if p.Kind == Source {
			src++
		}
		if p.Kind == Target {
			tgt++
		}
	}
	if src < 1 || src > MaxSources {
		return nil, errors.New("a level needs 1 to 6 lanterns")
	}
	if tgt < 1 || tgt > MaxTargets {
		return nil, errors.New("a level needs 1 to 10 crystals")
	}
	return l, nil
}

func parsePiece(tok string) (Piece, error) {
	bad := errors.New("bad piece token: " + tok)
	if len(tok) < 4 {
		return Piece{}, bad
	}
	x, okx := digit(tok[1])
	y, oky := digit(tok[2])
	if !okx || !oky {
		return Piece{}, bad
	}
	p := Piece{Kind: tok[0], X: x, Y: y}
	rest := tok[3:]
	turnFlag := func(c byte) bool {
		if c == 'r' {
			p.Turns = true
			return true
		}
		return c == '-'
	}
	switch p.Kind {
	case Source:
		if len(rest) != 3 {
			return p, bad
		}
		p.Color = ColorBits(rest[0])
		d, ok := digit(rest[1])
		if p.Color == 0 || !ok || d > 3 || !turnFlag(rest[2]) {
			return p, bad
		}
		p.State = d
	case Mirror, Half:
		if len(rest) != 2 {
			return p, bad
		}
		o, ok := digit(rest[0])
		if !ok || o > 1 || !turnFlag(rest[1]) {
			return p, bad
		}
		p.State = o
	case Filter, Target:
		if len(rest) != 2 || rest[1] != '-' {
			return p, bad
		}
		p.Color = ColorBits(rest[0])
		if p.Color == 0 {
			return p, bad
		}
	case Prism:
		if rest != "-" {
			return p, bad
		}
	default:
		return p, bad
	}
	return p, nil
}

// Encode writes a level back to its string form.
func (l *Level) Encode() string {
	var b strings.Builder
	b.WriteString("v1;")
	b.WriteString(strconv.Itoa(l.W))
	b.WriteByte(';')
	b.WriteString(strconv.Itoa(l.H))
	b.WriteByte(';')
	b.WriteString(l.Tiles)
	b.WriteByte(';')
	first := true
	for _, p := range l.Pieces {
		if p.Placed {
			continue
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(EncodePiece(p))
	}
	b.WriteString(";m")
	b.WriteByte(digitChar(l.InvMirror))
	b.WriteByte('h')
	b.WriteByte(digitChar(l.InvHalf))
	return b.String()
}

// EncodePiece writes one piece token.
func EncodePiece(p Piece) string {
	out := []byte{p.Kind, digitChar(p.X), digitChar(p.Y)}
	switch p.Kind {
	case Source:
		out = append(out, ColorLetter(p.Color), digitChar(p.State))
	case Mirror, Half:
		out = append(out, digitChar(p.State))
	case Filter, Target:
		out = append(out, ColorLetter(p.Color))
	}
	if p.Turns {
		out = append(out, 'r')
	} else {
		out = append(out, '-')
	}
	return string(out)
}

// Apply builds the final board described by a solution and returns it with its cost in moves.
func Apply(l *Level, sol string) ([]Piece, int, error) {
	ps := make([]Piece, len(l.Pieces))
	copy(ps, l.Pieces)
	if len(sol) > 400 {
		return nil, 0, errors.New("solution too long")
	}
	cost := 0
	usedM, usedH := 0, 0
	turned := make([]bool, len(ps))
	if sol != "" {
		for _, tok := range strings.Split(sol, ",") {
			bad := errors.New("bad solution token: " + tok)
			if len(tok) < 4 {
				return nil, 0, bad
			}
			x, okx := digit(tok[1])
			y, oky := digit(tok[2])
			if !okx || !oky {
				return nil, 0, bad
			}
			switch tok[0] {
			case 'r':
				v, ok := digit(tok[3])
				if len(tok) != 4 || !ok {
					return nil, 0, bad
				}
				i := PieceAt(ps, x, y)
				if i < 0 || i >= len(l.Pieces) || !ps[i].Turns {
					return nil, 0, errors.New("nothing to turn at " + tok)
				}
				if turned[i] {
					return nil, 0, errors.New("piece turned twice: " + tok)
				}
				turned[i] = true
				p := &ps[i]
				switch p.Kind {
				case Source:
					if v > 3 {
						return nil, 0, bad
					}
					cost += (v - p.State + 4) % 4
				case Mirror, Half:
					if v > 1 {
						return nil, 0, bad
					}
					if v != p.State {
						cost++
					}
				default:
					return nil, 0, bad
				}
				p.State = v
			case 'p':
				if len(tok) != 5 {
					return nil, 0, bad
				}
				o, ok := digit(tok[4])
				if !ok || o > 1 {
					return nil, 0, bad
				}
				var kind byte
				switch tok[3] {
				case 'm':
					kind = Mirror
					usedM++
				case 'h':
					kind = Half
					usedH++
				default:
					return nil, 0, bad
				}
				if usedM > l.InvMirror || usedH > l.InvHalf {
					return nil, 0, errors.New("not enough pieces in the satchel")
				}
				if x >= l.W || y >= l.H || l.Tile(x, y) != '.' || PieceAt(ps, x, y) >= 0 {
					return nil, 0, errors.New("cannot place a piece at " + tok)
				}
				ps = append(ps, Piece{Kind: kind, X: x, Y: y, State: o, Turns: true, Placed: true})
				turned = append(turned, true)
				cost += 1 + o
			default:
				return nil, 0, bad
			}
		}
	}
	return ps, cost, nil
}

// Seg is one straight stretch of light, in half-tile units (tile centre x,y is 2x,2y).
type Seg struct {
	X0, Y0, X1, Y1 int
	Color          int
}

// Result describes where the light went.
type Result struct {
	Solved bool
	Lit    int   // crystals receiving exactly their colour
	Hits   []int // colour mask received by each piece (targets only, indexed like the pieces)
	Segs   []Seg // every stretch of light, for drawing
}

type ray struct{ x, y, d, m int }

// Trace follows every beam across the board.
func Trace(l *Level, ps []Piece) Result {
	n := l.W * l.H
	at := make([]int, n)
	for i := range at {
		at[i] = -1
	}
	for i, p := range ps {
		at[p.Y*l.W+p.X] = i
	}
	hits := make([]int, len(ps))
	segs := []Seg{}
	seen := make([]byte, n*4) // bit m of seen[(cell*4)+d] marks a visited colour mask
	queue := []ray{}
	for _, p := range ps {
		if p.Kind == Source {
			queue = append(queue, ray{p.X, p.Y, p.State, p.Color})
		}
	}
	steps := 0
	for len(queue) > 0 && steps < 4096 {
		steps++
		r := queue[0]
		queue = queue[1:]
		x, y, d, m := r.x, r.y, r.d, r.m
		sx, sy := x, y
		cut := func(ex, ey int) {
			segs = append(segs, Seg{sx * 2, sy * 2, ex, ey, m})
		}
		for {
			x += dx[d]
			y += dy[d]
			if x < 0 || y < 0 || x >= l.W || y >= l.H {
				cut(x*2-dx[d], y*2-dy[d])
				break
			}
			if l.Tiles[y*l.W+x] == '#' {
				cut(x*2-dx[d], y*2-dy[d])
				break
			}
			i := at[y*l.W+x]
			if i < 0 {
				continue
			}
			key := (y*l.W+x)*4 + d
			bit := byte(1) << uint(m)
			if seen[key]&bit != 0 {
				cut(x*2, y*2)
				break
			}
			seen[key] |= bit
			p := ps[i]
			stop := false
			cut(x*2, y*2)
			sx, sy = x, y
			switch p.Kind {
			case Target:
				hits[i] |= m
				stop = true
			case Source:
				stop = true
			case Mirror:
				d = mirror[p.State][d]
			case Half:
				queue = append(queue, ray{x, y, mirror[p.State][d], m})
			case Filter:
				m &= p.Color
				if m == 0 {
					stop = true
				}
			case Prism:
				if m&Red != 0 {
					queue = append(queue, ray{x, y, (d + 3) % 4, Red})
				}
				if m&Blue != 0 {
					queue = append(queue, ray{x, y, (d + 1) % 4, Blue})
				}
				if m&Green != 0 {
					m = Green
				} else {
					stop = true
				}
			}
			if stop {
				break
			}
		}
	}
	res := Result{Hits: hits, Solved: true, Segs: segs}
	for i, p := range ps {
		if p.Kind != Target {
			continue
		}
		if hits[i] == p.Color {
			res.Lit++
		} else {
			res.Solved = false
		}
	}
	return res
}

// Verify checks a solution: it returns its cost when every crystal is lit.
func Verify(l *Level, sol string) (int, error) {
	ps, cost, err := Apply(l, sol)
	if err != nil {
		return 0, err
	}
	if !Trace(l, ps).Solved {
		return 0, errors.New("not every crystal is lit with its colour")
	}
	return cost, nil
}

// Turnable reports how many of the level's own pieces the player may turn.
func (l *Level) Turnable() int {
	n := 0
	for _, p := range l.Pieces {
		if p.Turns {
			n++
		}
	}
	return n
}
