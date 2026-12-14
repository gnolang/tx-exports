// Package minefield builds a Dig board from public facts and a revealed day
// secret, and replays a player's move log on it. Everything is deterministic:
// sha256 and integer maths only, so the web app (TypeScript) and the realm
// rebuild exactly the same board.
//
// Seed:  sha256("dig|v1|" + portal + "|" + date + "|" + secret + "|" + random + "|" + scope)
// RNG:   draw k = first 8 bytes of sha256(seed || uint64be(k)) as uint64, mod bound
package minefield

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"strings"
)

// Tier sizes. Density stays between 15 and 16 percent.
type TierSize struct {
	Cols, Rows, Mines int
}

var Tiers = []TierSize{
	{8, 8, 10},   // Common
	{9, 9, 13},   // Uncommon
	{10, 10, 16}, // Rare
	{12, 12, 22}, // Epic
	{14, 14, 30}, // Legendary
}

var TierNames = []string{"Common", "Uncommon", "Rare", "Epic", "Legendary"}

// Traits are the four Portal traits that change the rules.
type Traits struct {
	Tier   int  // 0..4
	Core   int  // 0 none, 1 plain peek, 2 wide peek
	Shield bool // solid frame: survives one mine
	Sigil  bool // flags one real mine for you
}

// Board is a fully built board. Mines are only known once the day secret is out.
type Board struct {
	Seed     string // hex
	Cols     int
	Rows     int
	Mines    int
	Mine     []bool
	Adj      []int
	FreePeek int // -1 when none
	FreeFlag int // -1 when none
	Shields  int
	Traits   Traits
}

func sum(s string) []byte {
	h := sha256.Sum256([]byte(s))
	return h[:]
}

// Seed returns the hex board seed.
func Seed(portal int, date, secretHex, randomHex, scope string) string {
	return hex.EncodeToString(sum("dig|v1|" + strconv.Itoa(portal) + "|" + date + "|" +
		strings.ToLower(secretHex) + "|" + strings.ToLower(randomHex) + "|" + scope))
}

// Rng is a deterministic random stream.
type Rng struct {
	seed    []byte
	counter uint64
}

func NewRng(seedHex string) *Rng {
	b, err := hex.DecodeString(seedHex)
	if err != nil {
		panic("bad seed hex")
	}
	return &Rng{seed: b}
}

func (r *Rng) Next(bound int) int {
	if bound <= 0 {
		panic("bound must be positive")
	}
	buf := make([]byte, len(r.seed)+8)
	copy(buf, r.seed)
	binary.BigEndian.PutUint64(buf[len(r.seed):], r.counter)
	r.counter++
	h := sha256.Sum256(buf)
	v := binary.BigEndian.Uint64(h[:8])
	return int(v % uint64(bound))
}

// PickDistinct picks k distinct items (partial Fisher-Yates).
func PickDistinct(list []int, k int, r *Rng) []int {
	a := make([]int, len(list))
	copy(a, list)
	out := make([]int, 0, k)
	for i := 0; i < k; i++ {
		j := i + r.Next(len(a)-i)
		a[i], a[j] = a[j], a[i]
		out = append(out, a[i])
	}
	return out
}

func Neighbors(idx, cols, rows int) []int {
	x := idx % cols
	y := idx / cols
	out := make([]int, 0, 8)
	for dy := -1; dy <= 1; dy++ {
		for dx := -1; dx <= 1; dx++ {
			if dx == 0 && dy == 0 {
				continue
			}
			nx, ny := x+dx, y+dy
			if nx < 0 || ny < 0 || nx >= cols || ny >= rows {
				continue
			}
			out = append(out, ny*cols+nx)
		}
	}
	return out
}

func computeAdj(mine []bool, cols, rows int) []int {
	adj := make([]int, len(mine))
	for i := range mine {
		n := 0
		for _, j := range Neighbors(i, cols, rows) {
			if mine[j] {
				n++
			}
		}
		adj[i] = n
	}
	return adj
}

// Generate builds the board for a seed and a Portal's traits.
func Generate(seedHex string, t Traits) *Board {
	if t.Tier < 0 || t.Tier >= len(Tiers) {
		t.Tier = 0
	}
	sz := Tiers[t.Tier]
	total := sz.Cols * sz.Rows
	r := NewRng(seedHex)
	all := make([]int, total)
	for i := range all {
		all[i] = i
	}
	var mine []bool
	var adj []int
	// Retry until at least one open (zero) area exists.
	for nonce := 0; nonce < 50; nonce++ {
		mine = make([]bool, total)
		for _, i := range PickDistinct(all, sz.Mines, r) {
			mine[i] = true
		}
		adj = computeAdj(mine, sz.Cols, sz.Rows)
		ok := false
		for i := 0; i < total; i++ {
			if !mine[i] && adj[i] == 0 {
				ok = true
				break
			}
		}
		if ok {
			break
		}
	}
	safe := []int{}
	mines := []int{}
	for i := 0; i < total; i++ {
		if mine[i] {
			mines = append(mines, i)
		} else {
			safe = append(safe, i)
		}
	}
	b := &Board{Seed: seedHex, Cols: sz.Cols, Rows: sz.Rows, Mines: sz.Mines, Mine: mine, Adj: adj, FreePeek: -1, FreeFlag: -1, Traits: t}
	if t.Core > 0 {
		pool := safe
		if t.Core == 2 {
			zeros := []int{}
			for _, i := range safe {
				if adj[i] == 0 {
					zeros = append(zeros, i)
				}
			}
			if len(zeros) > 0 {
				pool = zeros
			}
		}
		b.FreePeek = pool[r.Next(len(pool))]
	}
	if t.Sigil {
		b.FreeFlag = mines[r.Next(len(mines))]
	}
	if t.Shield {
		b.Shields = 1
	}
	return b
}

func (b *Board) zone(c int) []int {
	return append([]int{c}, Neighbors(c, b.Cols, b.Rows)...)
}

func uniq(xs []int) []int {
	seen := map[int]bool{}
	out := []int{}
	for _, x := range xs {
		if !seen[x] {
			seen[x] = true
			out = append(out, x)
		}
	}
	return out
}

// FirstClick returns a copy of the board with mines moved away from the first
// click (and its neighbours where possible). The Sigil mine never moves and the
// free peek stays safe.
func (b *Board) FirstClick(click int) *Board {
	if click == b.FreeFlag {
		return b
	}
	total := b.Cols * b.Rows
	opts := [][]int{}
	if b.FreePeek >= 0 && b.Traits.Core == 2 {
		opts = append(opts, uniq(append(b.zone(click), b.zone(b.FreePeek)...)))
	}
	opts = append(opts, uniq(b.zone(click)))
	if b.FreePeek >= 0 {
		opts = append(opts, uniq([]int{click, b.FreePeek}))
	}
	opts = append(opts, []int{click})
	r := NewRng(hex.EncodeToString(sum("relocate|" + b.Seed + "|" + strconv.Itoa(click))))
	for _, z := range opts {
		inZone := map[int]bool{}
		for _, i := range z {
			inZone[i] = true
		}
		if b.FreePeek >= 0 {
			inZone[b.FreePeek] = true
		}
		movers := []int{}
		for _, i := range z {
			if b.Mine[i] && i != b.FreeFlag {
				movers = append(movers, i)
			}
		}
		if len(movers) == 0 {
			return b
		}
		dests := []int{}
		for i := 0; i < total; i++ {
			if !inZone[i] && !b.Mine[i] {
				dests = append(dests, i)
			}
		}
		if len(dests) < len(movers) {
			continue
		}
		next := make([]bool, total)
		copy(next, b.Mine)
		picks := PickDistinct(dests, len(movers), r)
		for k, m := range movers {
			next[m] = false
			next[picks[k]] = true
		}
		nb := *b
		nb.Mine = next
		nb.Adj = computeAdj(next, b.Cols, b.Rows)
		return &nb
	}
	return b
}

// Answer is what a tap shows: -1 for a mine, else the number of mines around.
func (b *Board) Answer(idx int) int {
	if b.Mine[idx] {
		return -1
	}
	return b.Adj[idx]
}

// ---------------------------------------------------------------------------
// Play and replay
// ---------------------------------------------------------------------------

const (
	Ready   = "ready"
	Playing = "playing"
	Won     = "won"
	Lost    = "lost"
)

type Move struct {
	Action byte // 'r' reveal, 'f' flag, 'c' chord
	Idx    int
}

type Game struct {
	Board       *Board
	Revealed    []bool
	Flagged     []bool
	Shielded    []int
	ShieldsLeft int
	Status      string
	Started     bool
	FirstClick  int
	Hit         int
	Moves       int
}

func NewGame(b *Board) *Game {
	n := b.Cols * b.Rows
	g := &Game{Board: b, Revealed: make([]bool, n), Flagged: make([]bool, n), ShieldsLeft: b.Shields, Status: Ready, FirstClick: -1, Hit: -1}
	if b.FreeFlag >= 0 {
		g.Flagged[b.FreeFlag] = true
	}
	return g
}

func (g *Game) over() bool { return g.Status == Won || g.Status == Lost }

func (g *Game) inRange(i int) bool { return i >= 0 && i < len(g.Revealed) }

func (g *Game) isShielded(i int) bool {
	for _, s := range g.Shielded {
		if s == i {
			return true
		}
	}
	return false
}

func (g *Game) open(start int) {
	b := g.Board
	stack := []int{start}
	for len(stack) > 0 {
		i := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if g.Revealed[i] || g.Flagged[i] {
			continue
		}
		if b.Mine[i] {
			g.Revealed[i] = true
			if g.ShieldsLeft > 0 {
				g.ShieldsLeft--
				g.Shielded = append(g.Shielded, i)
				continue
			}
			g.Hit = i
			g.Status = Lost
			return
		}
		g.Revealed[i] = true
		if b.Adj[i] == 0 {
			stack = append(stack, Neighbors(i, b.Cols, b.Rows)...)
		}
	}
}

func (g *Game) checkWin() {
	if g.Status != Playing {
		return
	}
	for i := range g.Revealed {
		if !g.Board.Mine[i] && !g.Revealed[i] {
			return
		}
	}
	g.Status = Won
}

// Reveal opens a cell. The first reveal is always safe.
func (g *Game) Reveal(i int) bool {
	if g.over() || !g.inRange(i) || g.Revealed[i] || g.Flagged[i] {
		return false
	}
	if !g.Started {
		g.Board = g.Board.FirstClick(i)
		g.Started = true
		g.FirstClick = i
		g.Status = Playing
		g.open(i)
		if g.Board.FreePeek >= 0 {
			g.open(g.Board.FreePeek)
		}
	} else {
		g.open(i)
	}
	g.Moves++
	g.checkWin()
	return true
}

func (g *Game) Flag(i int) bool {
	if g.over() || !g.inRange(i) || g.Revealed[i] || i == g.Board.FreeFlag {
		return false
	}
	g.Flagged[i] = !g.Flagged[i]
	g.Moves++
	return true
}

func (g *Game) Chord(i int) bool {
	if g.over() || !g.Started || !g.inRange(i) || !g.Revealed[i] {
		return false
	}
	b := g.Board
	if b.Mine[i] || b.Adj[i] == 0 {
		return false
	}
	around := Neighbors(i, b.Cols, b.Rows)
	marked := 0
	targets := []int{}
	for _, n := range around {
		if g.Flagged[n] || g.isShielded(n) {
			marked++
		}
		if !g.Revealed[n] && !g.Flagged[n] {
			targets = append(targets, n)
		}
	}
	if marked != b.Adj[i] || len(targets) == 0 {
		return false
	}
	for _, n := range targets {
		if g.over() {
			break
		}
		g.open(n)
	}
	g.Moves++
	g.checkWin()
	return true
}

// MaxMoves caps a move log so replay gas stays bounded.
const MaxMoves = 600

// ParseMoves reads "r12,f30,c44". Empty string means no moves.
func ParseMoves(s string) ([]Move, error) {
	out := []Move{}
	if s == "" {
		return out, nil
	}
	parts := strings.Split(s, ",")
	if len(parts) > MaxMoves {
		return nil, errorString("too many moves")
	}
	for _, p := range parts {
		if len(p) < 2 {
			return nil, errorString("bad move: " + p)
		}
		a := p[0]
		if a != 'r' && a != 'f' && a != 'c' {
			return nil, errorString("bad move action: " + p)
		}
		for k := 1; k < len(p); k++ {
			if p[k] < '0' || p[k] > '9' {
				return nil, errorString("bad move index: " + p)
			}
		}
		n, err := strconv.Atoi(p[1:])
		if err != nil || n < 0 {
			return nil, errorString("bad move index: " + p)
		}
		out = append(out, Move{Action: a, Idx: n})
	}
	return out, nil
}

type errorString string

func (e errorString) Error() string { return string(e) }

// Replay plays a move log on a fresh game. Moves that do nothing are skipped,
// exactly like in the browser.
func Replay(b *Board, moves []Move) *Game {
	g := NewGame(b)
	for _, m := range moves {
		switch m.Action {
		case 'r':
			g.Reveal(m.Idx)
		case 'f':
			g.Flag(m.Idx)
		case 'c':
			g.Chord(m.Idx)
		}
		if g.over() {
			break
		}
	}
	return g
}

// Fingerprint is the sha256 of a secret given as hex; it is what gets posted
// before the day starts.
func Fingerprint(secretHex string) (string, error) {
	b, err := hex.DecodeString(secretHex)
	if err != nil {
		return "", err
	}
	if len(b) != 32 {
		return "", errorString("secret must be 32 bytes")
	}
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:]), nil
}
