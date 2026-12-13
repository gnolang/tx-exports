// Package duel is the chess of the Duel world: the position, the legal moves,
// move text, and the endings the chain can see on its own. Squares run a1 = 0
// to h8 = 63. Upper-case letters are white, lower-case black, and '.' is empty.
package duel

import "strconv"

const (
	White = byte('w')
	Black = byte('b')
	Empty = byte('.')
)

// Pos is one position. It holds no history; the room keeps the repetition keys.
type Pos struct {
	B      [64]byte
	Turn   byte
	Castle string // the rights still held, from "KQkq"
	EP     int    // the en passant target square, or -1
	Half   int    // moves since the last capture or pawn move, in plies
	Full   int    // the move number, starting at 1
}

// Move is one move, as the rules found it.
type Move struct {
	From   int
	To     int
	Promo  byte // 'q', 'r', 'b' or 'n' on a promotion, otherwise 0
	Cap    byte // the piece taken, otherwise 0
	EP     bool
	Castle byte // 'k' for the king's side, 'q' for the queen's side, otherwise 0
	Double bool // a pawn's two-square first step
}

var (
	knightSteps = [8][2]int{{1, 2}, {2, 1}, {-1, 2}, {-2, 1}, {1, -2}, {2, -1}, {-1, -2}, {-2, -1}}
	kingSteps   = [8][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
	rookLines   = [4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
	bishopLines = [4][2]int{{1, 1}, {1, -1}, {-1, 1}, {-1, -1}}
)

// Start is the opening position. White moves first.
func Start() Pos {
	rows := "RNBQKBNR" + "PPPPPPPP" + "........" + "........" + "........" + "........" + "pppppppp" + "rnbqkbnr"
	var p Pos
	for i := 0; i < 64; i++ {
		p.B[i] = rows[i]
	}
	p.Turn = White
	p.Castle = "KQkq"
	p.EP = -1
	p.Full = 1
	return p
}

// SideOf is White, Black, or 0 for an empty square.
func SideOf(piece byte) byte {
	switch {
	case piece == Empty:
		return 0
	case piece >= 'A' && piece <= 'Z':
		return White
	default:
		return Black
	}
}

// Kind is the piece's lower-case letter.
func Kind(piece byte) byte {
	if piece >= 'A' && piece <= 'Z' {
		return piece + 32
	}
	return piece
}

// Other is the opposing side.
func Other(side byte) byte {
	if side == White {
		return Black
	}
	return White
}

func inside(f, r int) bool { return f >= 0 && f < 8 && r >= 0 && r < 8 }

func attacked(b *[64]byte, sq int, by byte) bool {
	f, r := sq%8, sq/8
	is := func(ff, rr int, kinds string) bool {
		piece := b[rr*8+ff]
		if piece == Empty || SideOf(piece) != by {
			return false
		}
		k := Kind(piece)
		for i := 0; i < len(kinds); i++ {
			if kinds[i] == k {
				return true
			}
		}
		return false
	}
	for _, d := range knightSteps {
		if inside(f+d[0], r+d[1]) && is(f+d[0], r+d[1], "n") {
			return true
		}
	}
	for _, d := range kingSteps {
		if inside(f+d[0], r+d[1]) && is(f+d[0], r+d[1], "k") {
			return true
		}
	}
	for _, d := range rookLines {
		ff, rr := f+d[0], r+d[1]
		for inside(ff, rr) {
			if b[rr*8+ff] != Empty {
				if is(ff, rr, "rq") {
					return true
				}
				break
			}
			ff += d[0]
			rr += d[1]
		}
	}
	for _, d := range bishopLines {
		ff, rr := f+d[0], r+d[1]
		for inside(ff, rr) {
			if b[rr*8+ff] != Empty {
				if is(ff, rr, "bq") {
					return true
				}
				break
			}
			ff += d[0]
			rr += d[1]
		}
	}
	pr := r - 1
	if by == Black {
		pr = r + 1
	}
	for _, df := range []int{-1, 1} {
		if inside(f+df, pr) && is(f+df, pr, "p") {
			return true
		}
	}
	return false
}

func kingSquare(b *[64]byte, side byte) int {
	king := byte('k')
	if side == White {
		king = 'K'
	}
	for i := 0; i < 64; i++ {
		if b[i] == king {
			return i
		}
	}
	return -1
}

// InCheck reports whether the side to move is in check.
func InCheck(p Pos) bool {
	return attacked(&p.B, kingSquare(&p.B, p.Turn), Other(p.Turn))
}

func pseudo(p *Pos) []Move {
	out := make([]Move, 0, 48)
	me, foe := p.Turn, Other(p.Turn)
	b := &p.B
	for sq := 0; sq < 64; sq++ {
		piece := b[sq]
		if SideOf(piece) != me {
			continue
		}
		f, r := sq%8, sq/8
		switch Kind(piece) {
		case 'p':
			dir, start, last := 1, 1, 7
			if me == Black {
				dir, start, last = -1, 6, 0
			}
			push := func(m Move) {
				if m.To/8 == last {
					for _, promo := range []byte("qrbn") {
						m.Promo = promo
						out = append(out, m)
					}
					return
				}
				out = append(out, m)
			}
			if inside(f, r+dir) && b[(r+dir)*8+f] == Empty {
				push(Move{From: sq, To: (r+dir)*8 + f})
				if r == start && b[(r+2*dir)*8+f] == Empty {
					out = append(out, Move{From: sq, To: (r+2*dir)*8 + f, Double: true})
				}
			}
			for _, df := range []int{-1, 1} {
				if !inside(f+df, r+dir) {
					continue
				}
				to := (r+dir)*8 + f + df
				if SideOf(b[to]) == foe {
					push(Move{From: sq, To: to, Cap: b[to]})
				} else if to == p.EP {
					taken := byte('p')
					if me == Black {
						taken = 'P'
					}
					out = append(out, Move{From: sq, To: to, Cap: taken, EP: true})
				}
			}
		case 'n', 'k':
			steps := knightSteps
			if Kind(piece) == 'k' {
				steps = kingSteps
			}
			for _, d := range steps {
				ff, rr := f+d[0], r+d[1]
				if !inside(ff, rr) || SideOf(b[rr*8+ff]) == me {
					continue
				}
				m := Move{From: sq, To: rr*8 + ff}
				if b[m.To] != Empty {
					m.Cap = b[m.To]
				}
				out = append(out, m)
			}
			if Kind(piece) == 'k' {
				out = appendCastles(out, p, sq)
			}
		default:
			var lines [][2]int
			switch Kind(piece) {
			case 'r':
				lines = rookLines[:]
			case 'b':
				lines = bishopLines[:]
			default:
				lines = append(append([][2]int{}, rookLines[:]...), bishopLines[:]...)
			}
			for _, d := range lines {
				ff, rr := f+d[0], r+d[1]
				for inside(ff, rr) {
					to := rr*8 + ff
					if SideOf(b[to]) == me {
						break
					}
					m := Move{From: sq, To: to}
					if b[to] != Empty {
						m.Cap = b[to]
					}
					out = append(out, m)
					if b[to] != Empty {
						break
					}
					ff += d[0]
					rr += d[1]
				}
			}
		}
	}
	return out
}

func appendCastles(out []Move, p *Pos, sq int) []Move {
	me, foe := p.Turn, Other(p.Turn)
	home, kingRight, queenRight, rook := 4, byte('K'), byte('Q'), byte('R')
	if me == Black {
		home, kingRight, queenRight, rook = 60, 'k', 'q', 'r'
	}
	b := &p.B
	if sq != home || attacked(b, home, foe) {
		return out
	}
	if has(p.Castle, kingRight) && b[home+3] == rook && b[home+1] == Empty && b[home+2] == Empty &&
		!attacked(b, home+1, foe) && !attacked(b, home+2, foe) {
		out = append(out, Move{From: home, To: home + 2, Castle: 'k'})
	}
	if has(p.Castle, queenRight) && b[home-4] == rook && b[home-1] == Empty && b[home-2] == Empty && b[home-3] == Empty &&
		!attacked(b, home-1, foe) && !attacked(b, home-2, foe) {
		out = append(out, Move{From: home, To: home - 2, Castle: 'q'})
	}
	return out
}

// Apply plays a move the rules produced and returns the next position.
func Apply(p Pos, m Move) Pos {
	me := p.Turn
	next := p
	piece := p.B[m.From]
	next.B[m.To] = piece
	if m.Promo != 0 {
		next.B[m.To] = m.Promo
		if me == White {
			next.B[m.To] = m.Promo - 32
		}
	}
	next.B[m.From] = Empty
	if m.EP {
		if me == White {
			next.B[m.To-8] = Empty
		} else {
			next.B[m.To+8] = Empty
		}
	}
	if m.Castle == 'k' {
		next.B[m.From+1], next.B[m.From+3] = next.B[m.From+3], Empty
	} else if m.Castle == 'q' {
		next.B[m.From-1], next.B[m.From-4] = next.B[m.From-4], Empty
	}
	rights := p.Castle
	if piece == 'K' {
		rights = drop(drop(rights, 'K'), 'Q')
	}
	if piece == 'k' {
		rights = drop(drop(rights, 'k'), 'q')
	}
	for _, corner := range [4]struct {
		sq    int
		right byte
	}{{0, 'Q'}, {7, 'K'}, {56, 'q'}, {63, 'k'}} {
		if m.From == corner.sq || m.To == corner.sq {
			rights = drop(rights, corner.right)
		}
	}
	next.Castle = rights
	next.EP = -1
	if m.Double {
		next.EP = (m.From + m.To) / 2
	}
	next.Half = p.Half + 1
	if Kind(piece) == 'p' || m.Cap != 0 {
		next.Half = 0
	}
	if me == Black {
		next.Full = p.Full + 1
	}
	next.Turn = Other(me)
	return next
}

// Legal is every legal move for the side to move.
func Legal(p Pos) []Move {
	all := pseudo(&p)
	out := make([]Move, 0, len(all))
	for _, m := range all {
		next := Apply(p, m)
		if !attacked(&next.B, kingSquare(&next.B, p.Turn), Other(p.Turn)) {
			out = append(out, m)
		}
	}
	return out
}

// Find picks the legal move from one square to another. promo is required on a
// promotion and refused otherwise.
func Find(legal []Move, from, to int, promo byte) (Move, bool) {
	for _, m := range legal {
		if m.From == from && m.To == to && m.Promo == promo {
			return m, true
		}
	}
	return Move{}, false
}

// NeedsPromotion reports a legal move between the squares that only exists as a promotion.
func NeedsPromotion(legal []Move, from, to int) bool {
	for _, m := range legal {
		if m.From == from && m.To == to && m.Promo != 0 {
			return true
		}
	}
	return false
}

// Insufficient reports a position neither side can mate from: kings alone,
// one minor piece, or bishops all on squares of one colour.
func Insufficient(p Pos) bool {
	var others []int
	for sq := 0; sq < 64; sq++ {
		piece := p.B[sq]
		if piece != Empty && Kind(piece) != 'k' {
			others = append(others, sq)
		}
	}
	if len(others) == 0 {
		return true
	}
	if len(others) == 1 {
		k := Kind(p.B[others[0]])
		return k == 'b' || k == 'n'
	}
	colour := -1
	for _, sq := range others {
		if Kind(p.B[sq]) != 'b' {
			return false
		}
		c := (sq%8 + sq/8) % 2
		if colour >= 0 && c != colour {
			return false
		}
		colour = c
	}
	return true
}

// Key identifies a position for repetition: the pieces, the side to move,
// the castling rights, and an en passant square only when a capture there is legal.
func Key(p Pos, legal []Move) string {
	ep := "-"
	for _, m := range legal {
		if m.EP {
			ep = Name(m.To)
			break
		}
	}
	return string(p.B[:]) + string(p.Turn) + p.Castle + ep
}

// SAN is a move's standard algebraic text, with + for check and # for mate.
// legal is the position's legal moves, and nextLegal the reply's.
func SAN(p Pos, m Move, legal []Move, next Pos, nextLegal []Move) string {
	var text string
	piece := p.B[m.From]
	switch {
	case m.Castle == 'k':
		text = "O-O"
	case m.Castle == 'q':
		text = "O-O-O"
	case Kind(piece) == 'p':
		if m.Cap != 0 {
			text = Name(m.From)[:1] + "x"
		}
		text += Name(m.To)
		if m.Promo != 0 {
			text += "=" + string(m.Promo-32)
		}
	default:
		text = string(Kind(piece) - 32)
		sameFile, sameRank, rival := false, false, false
		for _, o := range legal {
			if o.To != m.To || o.From == m.From || p.B[o.From] != piece {
				continue
			}
			rival = true
			if o.From%8 == m.From%8 {
				sameFile = true
			}
			if o.From/8 == m.From/8 {
				sameRank = true
			}
		}
		if rival {
			switch {
			case !sameFile:
				text += Name(m.From)[:1]
			case !sameRank:
				text += Name(m.From)[1:]
			default:
				text += Name(m.From)
			}
		}
		if m.Cap != 0 {
			text += "x"
		}
		text += Name(m.To)
	}
	if InCheck(next) {
		if len(nextLegal) == 0 {
			return text + "#"
		}
		return text + "+"
	}
	return text
}

// FEN is the position in Forsyth-Edwards notation.
func FEN(p Pos) string {
	out := ""
	for r := 7; r >= 0; r-- {
		gap := 0
		for f := 0; f < 8; f++ {
			piece := p.B[r*8+f]
			if piece == Empty {
				gap++
				continue
			}
			if gap > 0 {
				out += strconv.Itoa(gap)
				gap = 0
			}
			out += string(piece)
		}
		if gap > 0 {
			out += strconv.Itoa(gap)
		}
		if r > 0 {
			out += "/"
		}
	}
	castle := p.Castle
	if castle == "" {
		castle = "-"
	}
	ep := "-"
	if p.EP >= 0 {
		ep = Name(p.EP)
	}
	return out + " " + string(p.Turn) + " " + castle + " " + ep + " " + strconv.Itoa(p.Half) + " " + strconv.Itoa(p.Full)
}

// Name is a square's name, such as "e4".
func Name(sq int) string {
	return string([]byte{byte('a' + sq%8), byte('1' + sq/8)})
}

// Square reads a square's name. It accepts lower case only.
func Square(name string) (int, bool) {
	if len(name) != 2 || name[0] < 'a' || name[0] > 'h' || name[1] < '1' || name[1] > '8' {
		return 0, false
	}
	return int(name[0]-'a') + int(name[1]-'1')*8, true
}

func has(rights string, c byte) bool {
	for i := 0; i < len(rights); i++ {
		if rights[i] == c {
			return true
		}
	}
	return false
}

func drop(rights string, c byte) string {
	out := ""
	for i := 0; i < len(rights); i++ {
		if rights[i] != c {
			out += string(rights[i])
		}
	}
	return out
}
