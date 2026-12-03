package goban

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestCoords9x9And19x19(t *testing.T) {
	uassert.Equal(t, "A9", FormatCoord(Point{0, 0}, 9))
	uassert.Equal(t, "J1", FormatCoord(Point{8, 8}, 9))
	uassert.Equal(t, "E5", FormatCoord(Point{4, 4}, 9))
	uassert.Equal(t, "PASS", FormatCoord(NoPoint, 9))

	uassert.Equal(t, "A19", FormatCoord(Point{0, 0}, 19))
	uassert.Equal(t, "K10", FormatCoord(Point{9, 9}, 19))
	uassert.Equal(t, "T1", FormatCoord(Point{18, 18}, 19))

	// Round-trip every point on 19x19.
	for y := 0; y < 19; y++ {
		for x := 0; x < 19; x++ {
			s := FormatCoord(Point{x, y}, 19)
			p, err := ParseCoord(s, 19)
			uassert.NoError(t, err)
			assertPoint(t, Point{x, y}, p)
		}
	}

	// 'I' is skipped in Go coordinates.
	_, err := ParseCoord("I5", 19)
	uassert.ErrorIs(t, err, ErrInvalidCoord)
	_, err = ParseCoord("J10", 9)
	uassert.ErrorIs(t, err, ErrInvalidCoord)
	_, err = ParseCoord("A0", 9)
	uassert.ErrorIs(t, err, ErrInvalidCoord)
	_, err = ParseCoord("PASS", 9)
	uassert.ErrorIs(t, err, ErrInvalidCoord)

	p, isPass, err := ParseCoordOrPass(" pass ", 9)
	uassert.NoError(t, err)
	uassert.True(t, isPass)
	assertPoint(t, NoPoint, p)
}

func TestSGFCoordsAndStars(t *testing.T) {
	uassert.Equal(t, "aa", FormatSGFCoord(Point{0, 0}, 19))
	uassert.Equal(t, "jj", FormatSGFCoord(Point{9, 9}, 19))
	uassert.Equal(t, "", FormatSGFCoord(NoPoint, 19))

	p, isPass, err := ParseSGFCoord("tt", 19)
	uassert.NoError(t, err)
	uassert.True(t, isPass)
	assertPoint(t, NoPoint, p)

	_, _, err = ParseSGFCoord("tt", 9)
	uassert.ErrorIs(t, err, ErrInvalidCoord)

	uassert.Equal(t, 5, len(StarPoints(9)))
	uassert.Equal(t, 9, len(StarPoints(13)))
	uassert.Equal(t, 9, len(StarPoints(19)))
	uassert.Equal(t, 0, len(StarPoints(5)))
}

func TestScoreChineseEmptyWithKomi(t *testing.T) {
	b := mustBoard(t, 9)
	res, err := ScoreChinese(b, nil, 75) // 7.5 komi
	uassert.NoError(t, err)
	uassert.Equal(t, 0, res.BlackArea)
	uassert.Equal(t, 0, res.WhiteArea)
	uassert.Equal(t, 81, res.Neutral)
	assertStone(t, White, res.Winner)
	uassert.Equal(t, "W+7.5", res.Summary())
}

func TestScoreChineseSimplePartitionAndDeadStones(t *testing.T) {
	var bs, ws []Point
	for y := 0; y < 9; y++ {
		bs = append(bs, Point{3, y})
		ws = append(ws, Point{5, y})
	}
	ws = append(ws, Point{1, 1}) // dead White stone inside Black territory

	b, err := NewBoardWithSetup(9, bs, ws, Black)
	uassert.NoError(t, err)

	res, err := ScoreChinese(b, []Point{{1, 1}, {1, 1}}, 65) // duplicate dead point allowed
	uassert.NoError(t, err)
	uassert.Equal(t, 1, res.DeadWhite)
	uassert.Equal(t, 0, res.DeadBlack)
	uassert.Equal(t, 9, res.BlackStones)
	uassert.Equal(t, 27, res.BlackTerritory)
	uassert.Equal(t, 36, res.BlackArea)
	uassert.Equal(t, 9, res.WhiteStones)
	uassert.Equal(t, 27, res.WhiteTerritory)
	uassert.Equal(t, 36, res.WhiteArea)
	uassert.Equal(t, 9, res.Neutral)
	assertStone(t, White, res.Winner)
	uassert.Equal(t, "W+6.5", res.Summary())

	_, err = ScoreChinese(b, []Point{{0, 0}}, 65)
	uassert.ErrorIs(t, err, ErrInvalidDeadStone)

	_, err = ScoreChinese(b, []Point{{9, 0}}, 65)
	uassert.ErrorIs(t, err, ErrInvalidDeadStone)
}

func TestScoreChineseSekiWithSharedDame(t *testing.T) {
	b, err := NewBoardWithSetup(
		9,
		[]Point{{3, 0}, {3, 1}, {3, 2}, {2, 2}, {1, 2}, {0, 2}},
		[]Point{{0, 0}, {1, 0}, {0, 1}},
		Black,
	)
	uassert.NoError(t, err)

	res, err := ScoreChinese(b, nil, 0) // 0 komi
	uassert.NoError(t, err)
	uassert.Equal(t, 3, res.Neutral)
	uassert.Equal(t, 6, res.BlackStones)
	uassert.Equal(t, 3, res.WhiteStones)
	uassert.Equal(t, 69, res.BlackTerritory)
	uassert.Equal(t, 0, res.WhiteTerritory)
	uassert.Equal(t, 75, res.BlackArea)
	uassert.Equal(t, 3, res.WhiteArea)
	uassert.Equal(t, "B+72", res.Summary())
}

func TestScoreChineseJigo(t *testing.T) {
	b := mustBoard(t, 9)
	res, err := ScoreChinese(b, nil, 0)
	uassert.NoError(t, err)
	assertStone(t, Empty, res.Winner)
	uassert.Equal(t, "Jigo", res.Summary())
}

func TestSGFRoundTripAndEscapes(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "C3", "G7", "PASS", "C7")
	meta := SGFMeta{
		Event:      "Tengen Cup [Finals]",
		Date:       "2026-12-03",
		BlackName:  "Alice\\Bob",
		WhiteName:  "Carol",
		BlackRank:  "3d",
		WhiteRank:  "2d",
		Result:     "B+R",
		Rules:      "Chinese",
		Size:       9,
		KomiTenths: 75,
		Comment:    "Test [comment] with \\slash",
	}

	sgf := EncodeSGF(b, meta)
	uassert.True(t, strings.Contains(sgf, "SZ[9]"))
	uassert.True(t, strings.Contains(sgf, "KM[7.5]"))
	uassert.True(t, strings.Contains(sgf, `;B[ee];W[cg];B[gc];W[];B[cc]`))

	b2, meta2, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, 9, b2.Size)
	uassert.Equal(t, 5, b2.MoveCount())
	uassert.True(t, b.Hash == b2.Hash)
	uassert.Equal(t, "Tengen Cup [Finals]", meta2.Event)
	uassert.Equal(t, "Alice\\Bob", meta2.BlackName)
	uassert.Equal(t, "Test [comment] with \\slash", meta2.Comment)
	uassert.Equal(t, 75, meta2.KomiTenths)
	uassert.Equal(t, "B+R", meta2.Result)
}

func TestSGFVariationsSetupAndCompressedRect(t *testing.T) {
	sgf := `(;FF[4]GM[1]SZ[9]KM[6.5]AB[aa:ab]AW[ba]PL[W]
		(;W[ca];B[da](;W[ea])(;W[fa]))
		(;W[ha];B[ia])
	)`
	b, meta, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, 65, meta.KomiTenths)
	assertStone(t, Black, b.At(0, 0))
	assertStone(t, Black, b.At(0, 1))
	assertStone(t, White, b.At(1, 0))
	uassert.Equal(t, 3, b.MoveCount())
	assertStone(t, White, b.At(2, 0))
	assertStone(t, Black, b.At(3, 0))
	assertStone(t, White, b.At(4, 0))
	assertStone(t, Empty, b.At(5, 0))
	assertStone(t, Empty, b.At(7, 0))
}

func TestSGFClassicProOpeningEarReddening(t *testing.T) {
	// Opening 40 moves of the 1846 "Ear-Reddening Game"
	// (Honinbo Shusaku [B] vs Inoue Gennan Inseki [W], public domain),
	// up through the taisha joseki capture at qe.
	sgf := `(;FF[4]GM[1]SZ[19]KM[0]EV[Inoue Gennan Inseki vs. Honinbo Shusaku]DT[1846-09-11]
PB[Honinbo Shusaku]PW[Inoue Gennan Inseki]RE[B+2]
;B[qd];W[dc];B[pq];W[oc];B[cp];W[cf];B[ep];W[qo];B[pe];W[np]
;B[po];W[pp];B[op];W[qp];B[oq];W[oo];B[pn];W[qq];B[qr];W[pr]
;B[no];W[qm];B[pl];W[ql];B[pk];W[qk];B[pj];W[qj];B[pi];W[qi]
;B[qh];W[rh];B[qg];W[rg];B[rf];W[qf];B[pf];W[qe];B[re];W[pd])`
	b, meta, err := DecodeSGF(sgf)
	uassert.NoError(t, err)
	uassert.Equal(t, 19, b.Size)
	uassert.Equal(t, 40, b.MoveCount())
	uassert.Equal(t, "Honinbo Shusaku", meta.BlackName)
	uassert.Equal(t, "B+2", meta.Result)
	uassert.Equal(t, 2, b.BlackCaptures) // B[re] captured W[qe] and W[qf]
}

func TestSGFInvalidInputs(t *testing.T) {
	for _, bad := range []string{
		"",
		"not sgf",
		"(;GM[2]SZ[19])",
		"(;GM[1]SZ[11])",
		"(;GM[1]SZ[9];B[aa)",
		"(;GM[1]SZ[9];B[aa];B[bb])",
	} {
		_, _, err := DecodeSGF(bad)
		uassert.Error(t, err)
	}
}

func TestSVGRenderingAndMarkdown(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "C3", "D5")
	terr := make([]Stone, 81)
	terr[0] = Black
	svg := RenderSVG(b, SVGOptions{
		ShowCoords: true,
		Dead:       []Point{{2, 6}},
		Territory:  terr,
		Markers: []Marker{
			{Point: Point{4, 4}, Kind: "triangle"},
			{Point: Point{0, 0}, Kind: "square"},
			{Point: Point{8, 8}, Kind: "text", Label: "1"},
		},
	})
	uassert.True(t, strings.HasPrefix(svg, `<svg xmlns="http://www.w3.org/2000/svg"`))
	uassert.True(t, strings.HasSuffix(svg, `</svg>`))
	uassert.True(t, strings.Contains(svg, `<circle`))
	uassert.True(t, strings.Contains(svg, `<polygon`))
	uassert.True(t, strings.Contains(svg, `A`))
	uassert.True(t, strings.Contains(svg, `9`))

	mdImg := RenderSVGMarkdown(b, "Tengen board", SVGOptions{ShowCoords: true})
	uassert.True(t, strings.HasPrefix(mdImg, "![Tengen board](data:image/svg+xml;base64,"))
}

func TestASCIIRenderSnapshot(t *testing.T) {
	b := mustBoard(t, 9)
	playMoves(t, b, "E5", "C7")
	ascii := RenderASCII(b)
	uassert.True(t, strings.Contains(ascii, "A B C D E F G H J"))
	uassert.True(t, strings.Contains(ascii, "5 . . . . X . . . . 5"))
	uassert.True(t, strings.Contains(ascii, "7 . . O . . . + . . 7"))
}
