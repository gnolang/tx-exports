// Kibitz additions to the vendored GnoChess engine (this file is new, not
// part of the original GnoChess source). GPL-3.0, see NOTICE.

package chess

import (
	"errors"
	"strings"
)

var (
	ErrBadUCI      = errors.New("chess: malformed UCI move (want e.g. e2e4 or e7e8q)")
	ErrIllegalMove = errors.New("chess: illegal move in this position")
)

// ParseUCI parses a move in UCI long algebraic notation ("e2e4", "e7e8q").
// It checks the syntax only; legality is checked by PlayUCI.
func ParseUCI(s string) (Move, error) {
	if len(s) != 4 && len(s) != 5 {
		return Move{}, ErrBadUCI
	}
	for i := 0; i < 4; i += 2 {
		if s[i] < 'a' || s[i] > 'h' || s[i+1] < '1' || s[i+1] > '8' {
			return Move{}, ErrBadUCI
		}
	}
	m := Move{From: SquareFromString(s[0:2]), To: SquareFromString(s[2:4])}
	if len(s) == 5 {
		switch s[4] {
		case 'q':
			m.Promotion = PieceQueen
		case 'r':
			m.Promotion = PieceRook
		case 'b':
			m.Promotion = PieceBishop
		case 'n':
			m.Promotion = PieceKnight
		default:
			return Move{}, ErrBadUCI
		}
	}
	return m, nil
}

// PlayUCI validates the UCI move in p and returns the resulting position.
// A pawn move to the last rank must name its promotion piece, so the
// canonical spelling of every move is unique (no implicit queening).
func (p Position) PlayUCI(s string) (Position, error) {
	m, err := ParseUCI(s)
	if err != nil {
		return p, err
	}
	pc := p.B[m.From]
	if pc.StripColor() == PiecePawn && m.Promotion == 0 {
		if row, _ := m.To.Split(); row == 0 || row == 7 {
			return p, ErrIllegalMove
		}
	}
	np, ok := p.ValidateMove(m)
	if !ok {
		return p, ErrIllegalMove
	}
	return np, nil
}

// IsLegalUCI reports whether s is a legal move in p.
func (p Position) IsLegalUCI(s string) bool {
	_, err := p.PlayUCI(s)
	return err == nil
}

// FENKey returns the parts of a FEN that identify a position for our
// purposes: piece placement, side to move and castling rights. The en
// passant field is left out on purpose: engines disagree on whether to
// write it after every double pawn push (this engine) or only when a
// capture is possible (chess.js), and the move clocks carry no position
// information.
func FENKey(fen string) string {
	parts := strings.Fields(fen)
	if len(parts) < 3 {
		return fen
	}
	return parts[0] + " " + parts[1] + " " + parts[2]
}
