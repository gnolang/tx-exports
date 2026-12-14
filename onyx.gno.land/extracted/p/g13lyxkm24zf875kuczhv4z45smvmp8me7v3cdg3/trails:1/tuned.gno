package trails

import "strconv"

// Style is the overall behaviour of a no-code bot.
type Style int

const (
	Balanced   Style = iota // keeps room to move, no strong preference
	Aggressive              // chases the opponent to cut it off
	Cautious                // keeps away from the opponent and guards space
	Hugger                  // follows walls and packs its trail tightly
)

// Styles lists the styles by name, in order.
var Styles = [4]string{"balanced", "aggressive", "cautious", "hugger"}

// ParseStyle turns a style name into a Style.
func ParseStyle(s string) (Style, bool) {
	for i, n := range Styles {
		if n == s {
			return Style(i), true
		}
	}
	return 0, false
}

func (s Style) String() string {
	if s < Balanced || s > Hugger {
		return "unknown"
	}
	return Styles[s]
}

// Turn preferences for a no-code bot when two moves score the same.
const (
	TurnNone  = 0
	TurnLeft  = 1
	TurnRight = 2
)

// Settings fully describe a no-code bot. They are all a no-code bot is:
// the same settings always play the same way.
type Settings struct {
	Style Style
	Risk  int // 0 (very careful) to 10 (reckless)
	Turn  int // TurnNone, TurnLeft or TurnRight
}

// Validate reports a plain-language problem with the settings, or "".
func (s Settings) Validate() string {
	if s.Style < Balanced || s.Style > Hugger {
		return "style must be balanced, aggressive, cautious or hugger"
	}
	if s.Risk < 0 || s.Risk > 10 {
		return "risk must be between 0 and 10"
	}
	if s.Turn < TurnNone || s.Turn > TurnRight {
		return "turn must be none, left or right"
	}
	return ""
}

// String describes the settings, for example "aggressive, risk 7, turns left".
func (s Settings) String() string {
	out := s.Style.String() + ", risk " + strconv.Itoa(s.Risk)
	switch s.Turn {
	case TurnLeft:
		out += ", turns left"
	case TurnRight:
		out += ", turns right"
	}
	return out
}

// spaceLimit caps each flood fill, which keeps a no-code move cheap
// (about three small fills per move).
const spaceLimit = 30

// Tuned is the no-code bot: a fixed strategy driven only by its Settings.
// It never panics and its work per move is bounded, so a no-code bot can't
// crash a match or run out of gas.
type Tuned struct {
	S Settings
}

// leftOf and rightOf give the direction after a quarter turn.
func leftOf(d Dir) Dir  { return Dir((int(d) + 3) % 4) }
func rightOf(d Dir) Dir { return Dir((int(d) + 1) % 4) }

// Move picks the best-scoring safe move for the bot's settings.
func (t Tuned) Move(v *View) Dir {
	s := t.S
	if s.Validate() != "" {
		s = Settings{} // fall back to balanced, risk 0
	}
	gr := v.Grid()
	x, y := v.Me()
	ox, oy := v.Them()
	h := v.Heading()
	if h < Up || h > Left {
		h = Up
	}
	// try straight first, then the preferred turn, then the other turn
	first, second := leftOf(h), rightOf(h)
	if s.Turn == TurnRight {
		first, second = second, first
	}
	order := [3]Dir{h, first, second}
	bonus := [3]int{1, 0, 0}
	if s.Turn != TurnNone {
		bonus = [3]int{1, 2, 0}
	}
	need := 12 - s.Risk // cells of room the bot wants before it feels safe
	best, bestScore := h, -1<<30
	for i, d := range order {
		nx, ny := Step(x, y, d)
		if !gr.Free(nx, ny) {
			continue
		}
		k := ny*Width + nx
		gr[k] = Mine // pretend we moved, then measure our room
		space := Reachable(&gr, nx, ny, spaceLimit)
		blocked := 0
		for _, d2 := range Dirs {
			if !gr.Free(Step(nx, ny, d2)) {
				blocked++
			}
		}
		gr[k] = Empty
		dist := abs(nx-ox) + abs(ny-oy)
		score := space*4 + bonus[i]
		if space < need {
			score -= 1000 // a trap: only worth it if nothing else is safe
		}
		switch s.Style {
		case Aggressive:
			score += (Width + Height - dist) * (2 + s.Risk/2)
		case Cautious:
			score += dist * 3
		case Hugger:
			if blocked < 4 {
				score += blocked * 6
			}
		default:
			score += space
		}
		if dist == 1 && s.Risk < 7 {
			score -= 60 // the opponent may step into the same cell
		}
		if score > bestScore {
			best, bestScore = d, score
		}
	}
	return best
}

func abs(x int) int {
	if x < 0 {
		return -x
	}
	return x
}
