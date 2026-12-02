package pixelgrid

import (
	"errors"
	"strconv"
	"strings"
)

// Pixel is one (x, y, color) triple.
type Pixel struct {
	X, Y, C int
}

var (
	ErrEmptyStroke    = errors.New("stroke is empty")
	ErrStrokeTooLong  = errors.New("stroke has too many pixels")
	ErrMalformedPixel = errors.New(`malformed pixel, expected "x,y,color"`)
	ErrDuplicatePixel = errors.New("stroke paints the same pixel twice")
)

// ParseStroke parses a batch of pixels in the form "x,y,c;x,y,c;...".
// Whitespace around separators is ignored and a trailing ';' is allowed.
// It returns at most max pixels and rejects duplicate coordinates, so a
// stroke has a well-defined result regardless of ordering.
func ParseStroke(s string, max int) ([]Pixel, error) {
	s = strings.TrimSpace(s)
	s = strings.TrimSuffix(s, ";")
	if s == "" {
		return nil, ErrEmptyStroke
	}
	parts := strings.Split(s, ";")
	if len(parts) > max {
		return nil, ErrStrokeTooLong
	}
	seen := map[int]bool{}
	out := make([]Pixel, 0, len(parts))
	for _, part := range parts {
		fields := strings.Split(strings.TrimSpace(part), ",")
		if len(fields) != 3 {
			return nil, ErrMalformedPixel
		}
		var v [3]int
		for i, f := range fields {
			n, err := strconv.Atoi(strings.TrimSpace(f))
			if err != nil || n < 0 {
				return nil, ErrMalformedPixel
			}
			v[i] = n
		}
		key := v[0]*(MaxSide+1) + v[1]
		if v[0] <= MaxSide && v[1] <= MaxSide {
			if seen[key] {
				return nil, ErrDuplicatePixel
			}
			seen[key] = true
		}
		out = append(out, Pixel{X: v[0], Y: v[1], C: v[2]})
	}
	return out, nil
}
