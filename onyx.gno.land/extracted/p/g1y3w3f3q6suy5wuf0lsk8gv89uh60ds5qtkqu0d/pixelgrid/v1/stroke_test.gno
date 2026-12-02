package pixelgrid

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestParseStrokeValid(t *testing.T) {
	px, err := ParseStroke(" 1,2,3 ; 4, 5 ,6;", 4)
	uassert.NoError(t, err)
	uassert.Equal(t, 2, len(px))
	uassert.Equal(t, 1, px[0].X)
	uassert.Equal(t, 2, px[0].Y)
	uassert.Equal(t, 3, px[0].C)
	uassert.Equal(t, 4, px[1].X)
	uassert.Equal(t, 5, px[1].Y)
	uassert.Equal(t, 6, px[1].C)
}

func TestParseStrokeErrors(t *testing.T) {
	cases := []struct {
		in   string
		want error
	}{
		{"", ErrEmptyStroke},
		{" ; ", ErrEmptyStroke},
		{";;", ErrMalformedPixel},
		{"1,2", ErrMalformedPixel},
		{"1,2,3,4", ErrMalformedPixel},
		{"a,2,3", ErrMalformedPixel},
		{"-1,2,3", ErrMalformedPixel},
		{"1,2,3;1,2,4", ErrDuplicatePixel},
		{"1,1,1;2,2,2;3,3,3", ErrStrokeTooLong},
	}
	for _, tc := range cases {
		_, err := ParseStroke(tc.in, 2)
		uassert.ErrorIs(t, err, tc.want, "input: "+tc.in)
	}
}
