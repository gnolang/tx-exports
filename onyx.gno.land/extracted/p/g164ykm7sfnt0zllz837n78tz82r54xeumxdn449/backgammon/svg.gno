package backgammon

import (
	"encoding/base64"
	"strings"
)

// Board drawing, as SVG, from White's side: White's home board is bottom
// right. Points are labelled in the numbering of the side given, so a player
// reads their own point numbers.

const (
	svgW      = 640
	svgH      = 480
	boardTop  = 30
	boardBot  = 450
	leftX     = 30
	barX      = 270
	rightX    = 310
	trayX     = 565
	pointW    = 40
	triH      = 170
	checkerR  = 18
	maxStack  = 5
	colFrame  = "#4a2c17"
	colFelt   = "#1f4d3a"
	colTriA   = "#c9a66b"
	colTriB   = "#8a3324"
	colWhite  = "#f7f2e7"
	colWhiteS = "#8a7a5a"
	colBlack  = "#1c1c1c"
	colBlackS = "#6b6b6b"
)

// pointCol returns the left x of absolute point a and whether it is on top.
func pointCol(a int) (int, bool) {
	switch {
	case a <= 6:
		return rightX + 240 - a*pointW, false
	case a <= 12:
		return barX - (a-6)*pointW, false
	case a <= 18:
		return leftX + (a-13)*pointW, true
	}
	return rightX + (a-19)*pointW, true
}

type svgBuf struct{ b strings.Builder }

func (s *svgBuf) w(parts ...string) {
	for _, p := range parts {
		s.b.WriteString(p)
	}
}

func n(v int) string { return itoa(v) }

func (s *svgBuf) checker(cx, cy int, c Color, label string) {
	fill, stroke, text := colWhite, colWhiteS, colBlack
	if c == Black {
		fill, stroke, text = colBlack, colBlackS, colWhite
	}
	s.w(`<circle cx="`, n(cx), `" cy="`, n(cy), `" r="`, n(checkerR), `" fill="`, fill, `" stroke="`, stroke, `" stroke-width="2"/>`)
	s.w(`<circle cx="`, n(cx), `" cy="`, n(cy), `" r="`, n(checkerR-6), `" fill="none" stroke="`, stroke, `" stroke-width="1"/>`)
	if label != "" {
		s.w(`<text x="`, n(cx), `" y="`, n(cy+5), `" font-size="14" font-weight="bold" text-anchor="middle" fill="`, text, `">`, label, `</text>`)
	}
}

func (s *svgBuf) die(x, y, v int) {
	s.w(`<rect x="`, n(x), `" y="`, n(y), `" width="36" height="36" rx="6" fill="#fbf7ee" stroke="#3a2a1a" stroke-width="2"/>`)
	// pip positions on a 3x3 grid
	pips := map[int][]int{
		1: {4}, 2: {0, 8}, 3: {0, 4, 8}, 4: {0, 2, 6, 8}, 5: {0, 2, 4, 6, 8}, 6: {0, 2, 3, 5, 6, 8},
	}
	for _, p := range pips[v] {
		cx := x + 9 + (p%3)*9
		cy := y + 9 + (p/3)*9
		s.w(`<circle cx="`, n(cx), `" cy="`, n(cy), `" r="3.5" fill="#2a1a0e"/>`)
	}
}

// BoardSVG draws pos as an SVG document. toMove and the dice d1, d2 (0 when
// not rolled yet) are shown in the middle; labels follow numbering's side.
func BoardSVG(pos Position, toMove Color, d1, d2 int, numbering Color) string {
	s := &svgBuf{}
	s.w(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 `, n(svgW), ` `, n(svgH), `" width="`, n(svgW), `" height="`, n(svgH), `" font-family="sans-serif">`)
	s.w(`<rect width="`, n(svgW), `" height="`, n(svgH), `" rx="14" fill="`, colFrame, `"/>`)
	s.w(`<rect x="`, n(leftX), `" y="`, n(boardTop), `" width="240" height="420" fill="`, colFelt, `"/>`)
	s.w(`<rect x="`, n(rightX), `" y="`, n(boardTop), `" width="240" height="420" fill="`, colFelt, `"/>`)
	s.w(`<rect x="`, n(trayX), `" y="`, n(boardTop), `" width="50" height="420" rx="4" fill="#2b190c"/>`)

	for a := 1; a <= 24; a++ {
		x, top := pointCol(a)
		col := colTriA
		if a%2 == 0 {
			col = colTriB
		}
		base, tip := boardBot, boardBot-triH
		if top {
			base, tip = boardTop, boardTop+triH
		}
		s.w(`<polygon points="`, n(x), `,`, n(base), ` `, n(x+pointW), `,`, n(base), ` `, n(x+pointW/2), `,`, n(tip), `" fill="`, col, `"/>`)
		label := a
		if numbering == Black {
			label = 25 - a
		}
		ly := svgH - 12
		if top {
			ly = 21
		}
		s.w(`<text x="`, n(x+pointW/2), `" y="`, n(ly), `" font-size="13" text-anchor="middle" fill="#e9d9b5">`, n(label), `</text>`)

		cnt := int(pos.Points[a-1])
		c := White
		if cnt < 0 {
			c, cnt = Black, -cnt
		}
		for i := 0; i < cnt && i < maxStack; i++ {
			cy := boardBot - checkerR - i*2*checkerR
			if top {
				cy = boardTop + checkerR + i*2*checkerR
			}
			label := ""
			if i == maxStack-1 && cnt > maxStack {
				label = n(cnt)
			}
			s.checker(x+pointW/2, cy, c, label)
		}
	}

	// bar: White's waiting checkers above the middle, Black's below
	for i, c := range []Color{White, Black} {
		cnt := pos.OnBar(c)
		if cnt == 0 {
			continue
		}
		cy := 180
		if i == 1 {
			cy = 300
		}
		label := ""
		if cnt > 1 {
			label = n(cnt)
		}
		s.checker(barX+20, cy, c, label)
	}

	// borne-off checkers as slabs in the tray: White from the bottom, Black from the top
	for i := 0; i < pos.BorneOff(White); i++ {
		s.w(`<rect x="`, n(trayX+5), `" y="`, n(boardBot-(i+1)*11), `" width="40" height="9" rx="2" fill="`, colWhite, `"/>`)
	}
	for i := 0; i < pos.BorneOff(Black); i++ {
		s.w(`<rect x="`, n(trayX+5), `" y="`, n(boardTop+2+i*11), `" width="40" height="9" rx="2" fill="#000" stroke="`, colBlackS, `"/>`)
	}

	if d1 > 0 && d2 > 0 {
		x := rightX + 74
		if toMove == Black {
			x = leftX + 74
		}
		s.die(x, 222, d1)
		s.die(x+56, 222, d2)
	} else if toMove != 0 {
		x := rightX + 120
		if toMove == Black {
			x = leftX + 120
		}
		s.w(`<text x="`, n(x), `" y="`, n(246), `" font-size="15" text-anchor="middle" fill="#e9d9b5">`, toMove.String(), ` to roll</text>`)
	}
	s.w(`</svg>`)
	return s.b.String()
}

// BoardImage returns BoardSVG as a Markdown image, ready for a Render page.
func BoardImage(pos Position, toMove Color, d1, d2 int, numbering Color, alt string) string {
	svg := BoardSVG(pos, toMove, d1, d2, numbering)
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}
