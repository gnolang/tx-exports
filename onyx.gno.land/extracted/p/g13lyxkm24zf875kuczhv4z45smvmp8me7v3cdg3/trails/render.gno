package trails

import "strings"

// Emoji used to draw a board in gnoweb.
const (
	EmojiEmpty = "⬛"
	EmojiWall  = "🧱"
	EmojiA     = "🟦"
	EmojiB     = "🟧"
	EmojiHeadA = "🔵"
	EmojiHeadB = "🟠"
	EmojiCrash = "💥"
)

// Board draws the game as an emoji grid, one row per line. A crashed head is
// drawn as an explosion.
func Board(g *Game) string {
	var sb strings.Builder
	crashA := g.Result == WinB || g.Result == Draw && g.Turn < MaxTurns
	crashB := g.Result == WinA || g.Result == Draw && g.Turn < MaxTurns
	for y := 0; y < Height; y++ {
		for x := 0; x < Width; x++ {
			c := g.Cells[y*Width+x]
			switch {
			case x == g.Pos[0][0] && y == g.Pos[0][1]:
				if crashA {
					sb.WriteString(EmojiCrash)
				} else {
					sb.WriteString(EmojiHeadA)
				}
			case x == g.Pos[1][0] && y == g.Pos[1][1]:
				if crashB {
					sb.WriteString(EmojiCrash)
				} else {
					sb.WriteString(EmojiHeadB)
				}
			case c == 1:
				sb.WriteString(EmojiA)
			case c == 2:
				sb.WriteString(EmojiB)
			case c == 3:
				sb.WriteString(EmojiWall)
			default:
				sb.WriteString(EmojiEmpty)
			}
		}
		sb.WriteString("  \n")
	}
	return sb.String()
}

// NoMove encodes a move that was missing or out of range. It counts as a
// crash when applied.
const NoMove Dir = 4

func moveCode(d Dir) int {
	if d < Up || d > Left {
		return int(NoMove)
	}
	return int(d)
}

// EncodeMoves appends one turn to a replay string. Each turn is a single
// letter from 'A' to 'Y' holding both sides' moves (5 x 5 combinations).
func EncodeMoves(replay string, a, b Dir) string {
	return replay + string(rune('A'+moveCode(a)*5+moveCode(b)))
}

// DecodeTurn returns the two moves stored in a replay letter.
func DecodeTurn(c byte) (Dir, Dir) {
	v := int(c) - 'A'
	if v < 0 || v > 24 {
		return NoMove, NoMove
	}
	return Dir(v / 5), Dir(v % 5)
}

// Replay rebuilds a game from its seed and replay string, stopping after
// upTo turns (or at the end if upTo < 0).
func Replay(seed uint64, replay string, upTo int) *Game {
	g := NewGame(seed)
	for i := 0; i < len(replay); i++ {
		if upTo >= 0 && g.Turn >= upTo || g.Over() {
			break
		}
		a, b := DecodeTurn(replay[i])
		g.Apply(a, b)
	}
	return g
}
