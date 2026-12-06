// Package kifu is an on-chain library of classic Go game records with two tools
// built on p/goban: replay a record to any move, and draw a whole game as one
// self-playing SVG (SMIL animation, no JavaScript), so a gnoweb page can show a
// game playing itself.
package kifu

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
)

// Record is one classic game.
type Record struct {
	Slug     string
	Black    string
	White    string
	Date     string
	Result   string
	Featured bool
	Note     string
	SGF      string
}

// Title is "Black vs White".
func (r Record) Title() string {
	return r.Black + " vs " + r.White
}

// Year is the first four digits of the date, or "".
func (r Record) Year() string {
	if len(r.Date) >= 4 {
		return r.Date[:4]
	}
	return ""
}

var ErrUnknownRecord = errors.New("kifu: no record with that name")

// Count is the number of records in the library.
func Count() int { return len(records) }

// At returns the i-th record (0-based) in library order.
func At(i int) (Record, bool) {
	if i < 0 || i >= len(records) {
		return Record{}, false
	}
	return records[i], true
}

// Get returns the record with the given slug.
func Get(slug string) (Record, error) {
	for _, r := range records {
		if r.Slug == slug {
			return r, nil
		}
	}
	return Record{}, ErrUnknownRecord
}

// Featured returns the records marked as featured, in library order.
func Featured() []Record {
	var out []Record
	for _, r := range records {
		if r.Featured {
			out = append(out, r)
		}
	}
	return out
}

// Replay decodes an SGF record and plays it again from its setup up to move upto
// (0 = the starting position; a value past the end stops at the last move).
// It returns the board at that point and the total number of moves in the record.
func Replay(sgf string, upto int) (*goban.Board, int, error) {
	full, _, err := goban.DecodeSGF(sgf)
	if err != nil {
		return nil, 0, err
	}
	total := len(full.Moves)
	if upto < 0 {
		upto = 0
	}
	if upto > total {
		upto = total
	}
	b, err := startBoard(full)
	if err != nil {
		return nil, 0, err
	}
	for i := 0; i < upto; i++ {
		if err := playRecorded(b, full.Moves[i]); err != nil {
			return nil, 0, errors.New("kifu: move " + strconv.Itoa(i+1) + ": " + err.Error())
		}
	}
	return b, total, nil
}

func startBoard(full *goban.Board) (*goban.Board, error) {
	turn := full.InitialTurn
	if turn == goban.Empty {
		turn = goban.Black
	}
	return goban.NewBoardWithSetup(full.Size, full.SetupBlack, full.SetupWhite, turn)
}

// playRecorded plays a recorded move, following the record's colour even when a
// record has two moves of the same colour in a row (handicap and old records do).
func playRecorded(b *goban.Board, mv goban.Move) error {
	b.Turn = mv.Color
	if mv.Pass {
		return b.Pass()
	}
	_, err := b.Play(mv.Point.X, mv.Point.Y)
	return err
}

// Highlight marks one move in an animation with a ring and a caption.
type Highlight struct {
	Move  int // 1-based move number
	Label string
}

// AnimOptions configures AnimatedSVG.
type AnimOptions struct {
	MillisPerMove int // default 220
	HoldMillis    int // pause on the final position before the loop restarts; default 6000
	MaxMoves      int // 0 = whole game
	Highlights    []Highlight
}

type stoneSpan struct {
	x, y      int
	color     goban.Stone
	from, to  int // move index placed, move index removed (-1 = stays)
	moveIndex int
}

// AnimatedSVG draws the record as a looping SVG animation: every stone appears at
// its move and disappears when it is captured, a red dot marks the last move, and
// highlighted moves get a ring and a caption.
func AnimatedSVG(sgf string, opts AnimOptions) (string, error) {
	full, _, err := goban.DecodeSGF(sgf)
	if err != nil {
		return "", err
	}
	b, err := startBoard(full)
	if err != nil {
		return "", err
	}
	moves := full.Moves
	if opts.MaxMoves > 0 && opts.MaxMoves < len(moves) {
		moves = moves[:opts.MaxMoves]
	}
	step := opts.MillisPerMove
	if step <= 0 {
		step = 220
	}
	hold := opts.HoldMillis
	if hold <= 0 {
		hold = 6000
	}

	// Track which stone sits on which point so captures end the right span.
	spans := []stoneSpan{}
	onPoint := make([]int, b.Size*b.Size)
	for i := range onPoint {
		onPoint[i] = -1
	}
	for _, p := range full.SetupBlack {
		onPoint[p.Y*b.Size+p.X] = len(spans)
		spans = append(spans, stoneSpan{x: p.X, y: p.Y, color: goban.Black, from: 0, to: -1, moveIndex: -1})
	}
	for _, p := range full.SetupWhite {
		onPoint[p.Y*b.Size+p.X] = len(spans)
		spans = append(spans, stoneSpan{x: p.X, y: p.Y, color: goban.White, from: 0, to: -1, moveIndex: -1})
	}
	for i, mv := range moves {
		b.Turn = mv.Color
		if mv.Pass {
			if err := b.Pass(); err != nil {
				return "", err
			}
			continue
		}
		captured, err := b.Play(mv.Point.X, mv.Point.Y)
		if err != nil {
			return "", errors.New("kifu: move " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		for _, c := range captured {
			if s := onPoint[c.Y*b.Size+c.X]; s >= 0 {
				spans[s].to = i + 1
				onPoint[c.Y*b.Size+c.X] = -1
			}
		}
		onPoint[mv.Point.Y*b.Size+mv.Point.X] = len(spans)
		spans = append(spans, stoneSpan{x: mv.Point.X, y: mv.Point.Y, color: mv.Color, from: i + 1, to: -1, moveIndex: i})
	}

	empty, err := goban.NewBoard(full.Size)
	if err != nil {
		return "", err
	}
	base := goban.RenderSVG(empty, goban.SVGOptions{ShowCoords: true})
	base = strings.TrimSuffix(strings.TrimSpace(base), "</svg>")

	cell, margin := geometry(full.Size)
	stoneR := (cell * 45) / 100
	plies := len(moves)
	totalMs := plies*step + hold
	at := func(moveNo int) string { return secs(moveNo * step) }

	var sb strings.Builder
	sb.WriteString(base)
	// One clock drives every element; when it ends the whole game starts again.
	sb.WriteString(`<rect width="0" height="0"><animate id="k" attributeName="x" from="0" to="0" dur="`)
	sb.WriteString(secs(totalMs))
	sb.WriteString(`" begin="0s;k.end"/></rect>`)

	for _, colour := range []goban.Stone{goban.Black, goban.White} {
		if colour == goban.Black {
			sb.WriteString(`<g fill="#18181B" stroke="#09090B" stroke-width="1">`)
		} else {
			sb.WriteString(`<g fill="#FAF8F5" stroke="#52525B" stroke-width="1">`)
		}
		for _, s := range spans {
			if s.color != colour {
				continue
			}
			end := plies
			if s.to >= 0 {
				end = s.to
			}
			sb.WriteString(`<circle cx="`)
			sb.WriteString(strconv.Itoa(margin + s.x*cell))
			sb.WriteString(`" cy="`)
			sb.WriteString(strconv.Itoa(margin + s.y*cell))
			sb.WriteString(`" r="`)
			sb.WriteString(strconv.Itoa(stoneR))
			if s.from == 0 {
				// Setup stones stay until they are captured.
				sb.WriteString(`"`)
				if s.to >= 0 {
					sb.WriteString(`><set attributeName="opacity" to="0" begin="k.begin+`)
					sb.WriteString(at(s.to))
					sb.WriteString(`" dur="`)
					sb.WriteString(secs((plies-s.to)*step + hold))
					sb.WriteString(`"/></circle>`)
				} else {
					sb.WriteString(`/>`)
				}
				continue
			}
			sb.WriteString(`" opacity="0"><set attributeName="opacity" to="1" begin="k.begin+`)
			sb.WriteString(at(s.from))
			sb.WriteString(`" dur="`)
			if s.to >= 0 {
				sb.WriteString(secs((end - s.from) * step))
			} else {
				sb.WriteString(secs((plies-s.from)*step + hold))
			}
			sb.WriteString(`"/></circle>`)
		}
		sb.WriteString(`</g>`)
	}

	// Last-move dot: one element whose position steps through the game.
	if len(spans) > 0 && plies > 0 {
		var xs, ys, keys []string
		for _, s := range spans {
			if s.moveIndex < 0 {
				continue
			}
			xs = append(xs, strconv.Itoa(margin+s.x*cell))
			ys = append(ys, strconv.Itoa(margin+s.y*cell))
			keys = append(keys, ratio(s.from*step, totalMs))
		}
		if len(xs) > 0 {
			sb.WriteString(`<circle r="`)
			dot := stoneR / 3
			if dot < 3 {
				dot = 3
			}
			sb.WriteString(strconv.Itoa(dot))
			sb.WriteString(`" fill="#E11D48" opacity="0"><set attributeName="opacity" to="1" begin="k.begin+`)
			sb.WriteString(at(1))
			sb.WriteString(`" dur="`)
			sb.WriteString(secs((plies-1)*step + hold))
			sb.WriteString(`"/>`)
			for axis, vals := range [][]string{xs, ys} {
				name := "cx"
				if axis == 1 {
					name = "cy"
				}
				sb.WriteString(`<animate attributeName="` + name + `" calcMode="discrete" begin="k.begin" dur="`)
				sb.WriteString(secs(totalMs))
				sb.WriteString(`" values="`)
				sb.WriteString(strings.Join(vals, ";"))
				sb.WriteString(`" keyTimes="0`)
				for i := 1; i < len(keys); i++ {
					sb.WriteString(";" + keys[i])
				}
				sb.WriteString(`"/>`)
			}
			sb.WriteString(`</circle>`)
		}
	}

	// Highlighted moves: a ring on the stone and a caption across the top.
	size := margin*2 + (full.Size-1)*cell
	for _, h := range opts.Highlights {
		if h.Move < 1 || h.Move > plies || moves[h.Move-1].Pass {
			continue
		}
		mv := moves[h.Move-1]
		cx := margin + mv.Point.X*cell
		cy := margin + mv.Point.Y*cell
		// The caption sits in the half of the board away from the move, so it never
		// covers the stone it talks about.
		capY := size / 4
		if cy < size/2 {
			capY = (size * 3) / 4
		}
		show := 4000
		if (plies-h.Move)*step+hold < show {
			show = (plies-h.Move)*step + hold
		}
		sb.WriteString(`<g opacity="0"><set attributeName="opacity" to="1" begin="k.begin+`)
		sb.WriteString(at(h.Move))
		sb.WriteString(`" dur="`)
		sb.WriteString(secs(show))
		sb.WriteString(`"/><circle cx="`)
		sb.WriteString(strconv.Itoa(cx))
		sb.WriteString(`" cy="`)
		sb.WriteString(strconv.Itoa(cy))
		sb.WriteString(`" r="`)
		sb.WriteString(strconv.Itoa(stoneR + 6))
		sb.WriteString(`" fill="none" stroke="#E11D48" stroke-width="3"/><rect x="`)
		sb.WriteString(strconv.Itoa(margin))
		sb.WriteString(`" y="`)
		sb.WriteString(strconv.Itoa(capY - 18))
		sb.WriteString(`" width="`)
		sb.WriteString(strconv.Itoa(size - 2*margin))
		sb.WriteString(`" height="36" rx="8" fill="#18181B" opacity="0.86"/><text x="`)
		sb.WriteString(strconv.Itoa(size / 2))
		sb.WriteString(`" y="`)
		sb.WriteString(strconv.Itoa(capY + 6))
		sb.WriteString(`" text-anchor="middle" font-family="ui-sans-serif,system-ui,sans-serif" font-size="16" font-weight="700" fill="#FAF8F5">`)
		sb.WriteString(escapeXML(h.Label))
		sb.WriteString(`</text></g>`)
	}

	sb.WriteString(`</svg>`)
	return sb.String(), nil
}

// geometry mirrors p/goban's default cell size and coordinate margin.
func geometry(size int) (cell, margin int) {
	switch size {
	case 9:
		cell = 38
	case 13:
		cell = 30
	default:
		cell = 24
	}
	return cell, cell + 14
}

// secs formats milliseconds as an SVG clock value such as "12.34s".
func secs(ms int) string {
	whole := ms / 1000
	frac := (ms % 1000) / 10
	s := strconv.Itoa(whole) + "."
	if frac < 10 {
		s += "0"
	}
	return s + strconv.Itoa(frac) + "s"
}

// ratio formats part/total with four decimals for keyTimes.
func ratio(part, total int) string {
	if total <= 0 {
		return "0"
	}
	v := (part * 10000) / total
	if v > 10000 {
		v = 10000
	}
	s := strconv.Itoa(v)
	for len(s) < 5 {
		s = "0" + s
	}
	return s[:len(s)-4] + "." + s[len(s)-4:]
}

func escapeXML(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")
	return r.Replace(s)
}
