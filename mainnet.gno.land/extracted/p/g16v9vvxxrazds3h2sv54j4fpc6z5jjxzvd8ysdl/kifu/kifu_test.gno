package kifu

import (
	"strings"
	"testing"

	"gno.land/p/g16v9vvxxrazds3h2sv54j4fpc6z5jjxzvd8ysdl/goban"
	"gno.land/p/nt/uassert/v0"
)

func TestEveryRecordReplaysToTheEnd(t *testing.T) {
	uassert.Equal(t, 111, Count())
	for i := 0; i < Count(); i++ {
		r, _ := At(i)
		b, total, err := Replay(r.SGF, 1<<30)
		if err != nil {
			t.Fatalf("%s: %s", r.Slug, err.Error())
		}
		if total == 0 || b.MoveCount() != total {
			t.Fatalf("%s: replayed %d of %d moves", r.Slug, b.MoveCount(), total)
		}
	}
}

func TestEarReddeningGame(t *testing.T) {
	r, err := Get("ear-reddening-1846")
	uassert.NoError(t, err)
	uassert.Equal(t, "Yasuda Shusaku", r.Black)
	uassert.Equal(t, "Inoue Gennan Inseki", r.White)
	uassert.Equal(t, "B+2", r.Result)
	uassert.Equal(t, "1846", r.Year())
	uassert.True(t, r.Featured)

	_, total, err := Replay(r.SGF, 0)
	uassert.NoError(t, err)
	uassert.Equal(t, 325, total)

	// Move 127 is Black's ear-reddening move at K11 (SGF "ji"), next to the centre.
	b, _, err := Replay(r.SGF, 127)
	uassert.NoError(t, err)
	uassert.Equal(t, 127, b.MoveCount())
	uassert.True(t, b.HasLastMove)
	uassert.Equal(t, "K11", goban.FormatCoord(b.LastMove.Point, 19))
}

func TestReplayClampsAndRejects(t *testing.T) {
	r, _ := Get("shusaku-001")
	b, total, err := Replay(r.SGF, -5)
	uassert.NoError(t, err)
	uassert.Equal(t, 0, b.MoveCount())
	b, _, _ = Replay(r.SGF, total+100)
	uassert.Equal(t, total, b.MoveCount())
	_, err = Get("no-such-game")
	uassert.Error(t, err)
	_, _, err = Replay("not an sgf", 3)
	uassert.Error(t, err)
}

func TestAnimatedSVG(t *testing.T) {
	r, _ := Get("ear-reddening-1846")
	svg, err := AnimatedSVG(r.SGF, AnimOptions{Highlights: []Highlight{{Move: 127, Label: "Move 127: the ear-reddening move"}}})
	uassert.NoError(t, err)
	uassert.True(t, strings.HasPrefix(svg, "<svg"))
	uassert.True(t, strings.HasSuffix(svg, "</svg>"))
	// One appearing stone per move: 325 moves, no passes in this record.
	uassert.Equal(t, 325, strings.Count(svg, `<set attributeName="opacity" to="1" begin="k.begin+`)-2)
	uassert.True(t, strings.Contains(svg, "ear-reddening move"))
	uassert.True(t, strings.Contains(svg, `begin="0s;k.end"`))
	// Total length: 325 moves x 0.22 s + 6 s hold.
	uassert.True(t, strings.Contains(svg, `dur="77.50s" begin="0s;k.end"`))
	uassert.True(t, len(svg) < 120000)

	short, err := AnimatedSVG(r.SGF, AnimOptions{MaxMoves: 10, MillisPerMove: 500, HoldMillis: 1000})
	uassert.NoError(t, err)
	uassert.True(t, strings.Contains(short, `dur="6.00s" begin="0s;k.end"`))
}

func TestClockFormatting(t *testing.T) {
	uassert.Equal(t, "0.00s", secs(0))
	uassert.Equal(t, "0.22s", secs(220))
	uassert.Equal(t, "77.50s", secs(77500))
	uassert.Equal(t, "0.5000", ratio(1, 2))
	uassert.Equal(t, "0.0028", ratio(220, 77500))
	uassert.Equal(t, "1.0000", ratio(5, 5))
}
