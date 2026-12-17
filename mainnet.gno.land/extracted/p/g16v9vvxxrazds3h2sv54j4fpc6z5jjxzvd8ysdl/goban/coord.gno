package goban

import (
	"errors"
	"strconv"
	"strings"
)

// ColLetters lists standard Go column letters from left to right (I is omitted).
const ColLetters = "ABCDEFGHJKLMNOPQRST"

var ErrInvalidCoord = errors.New("goban: invalid coordinate")

// FormatCoord formats a board point into standard Go notation (e.g. "D4").
// Returns "PASS" if p is NoPoint or outside the board.
func FormatCoord(p Point, size int) string {
	if !p.IsValid(size) || size < 1 || size > len(ColLetters) {
		return "PASS"
	}
	col := ColLetters[p.X : p.X+1]
	row := strconv.Itoa(size - p.Y)
	return col + row
}

// ParseCoord parses standard Go notation (e.g. "D4", "q16") into a Point.
// It rejects "PASS"; use ParseCoordOrPass when passes are allowed.
func ParseCoord(s string, size int) (Point, error) {
	p, isPass, err := ParseCoordOrPass(s, size)
	if err != nil {
		return NoPoint, err
	}
	if isPass {
		return NoPoint, ErrInvalidCoord
	}
	return p, nil
}

// ParseCoordOrPass parses either a Go coordinate (e.g. "D4") or "PASS".
func ParseCoordOrPass(s string, size int) (Point, bool, error) {
	if !IsSupportedSize(size) {
		return NoPoint, false, ErrInvalidSize
	}
	clean := strings.TrimSpace(strings.ToUpper(s))
	if clean == "PASS" {
		return NoPoint, true, nil
	}
	if len(clean) < 2 || len(clean) > 3 {
		return NoPoint, false, ErrInvalidCoord
	}
	colChar := clean[0]
	colIdx := -1
	for i := 0; i < size; i++ {
		if ColLetters[i] == colChar {
			colIdx = i
			break
		}
	}
	if colIdx < 0 {
		return NoPoint, false, ErrInvalidCoord
	}
	rowNum, err := strconv.Atoi(clean[1:])
	if err != nil || rowNum < 1 || rowNum > size {
		return NoPoint, false, ErrInvalidCoord
	}
	return Point{X: colIdx, Y: size - rowNum}, false, nil
}

// FormatSGFCoord converts a Point into two-letter SGF coordinates (or "" for pass).
func FormatSGFCoord(p Point, size int) string {
	if !p.IsValid(size) {
		return ""
	}
	return string([]byte{byte('a' + p.X), byte('a' + p.Y)})
}

// ParseSGFCoord converts two-letter SGF coordinates into a Point.
// Empty string "" (and "tt" on 19x19) represents a pass.
func ParseSGFCoord(s string, size int) (Point, bool, error) {
	if !IsSupportedSize(size) {
		return NoPoint, false, ErrInvalidSize
	}
	if s == "" || (size == 19 && s == "tt") {
		return NoPoint, true, nil
	}
	if len(s) != 2 {
		return NoPoint, false, ErrInvalidCoord
	}
	x := int(s[0] - 'a')
	y := int(s[1] - 'a')
	p := Point{X: x, Y: y}
	if !p.IsValid(size) {
		return NoPoint, false, ErrInvalidCoord
	}
	return p, false, nil
}

// StarPoints returns the standard hoshi (star point) intersections for size 9, 13, or 19.
func StarPoints(size int) []Point {
	switch size {
	case 9:
		return []Point{
			{2, 2}, {6, 2},
			{4, 4},
			{2, 6}, {6, 6},
		}
	case 13:
		return []Point{
			{3, 3}, {6, 3}, {9, 3},
			{3, 6}, {6, 6}, {9, 6},
			{3, 9}, {6, 9}, {9, 9},
		}
	case 19:
		coords := [3]int{3, 9, 15}
		pts := make([]Point, 0, 9)
		for _, y := range coords {
			for _, x := range coords {
				pts = append(pts, Point{X: x, Y: y})
			}
		}
		return pts
	default:
		return nil
	}
}
