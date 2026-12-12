package levy

import (
	"testing"

	"gno.land/p/nt/uassert/v0"
)

func TestGnotFormatting(cur realm, t *testing.T) {
	cases := map[int64]string{
		0:       "0 GNOT",
		50000:   "0.05 GNOT",
		100000:  "0.1 GNOT",
		1020000: "1.02 GNOT",
		1:       "0.000001 GNOT",
		5000000: "5 GNOT",
		150000:  "0.15 GNOT",
	}
	for u, want := range cases {
		uassert.Equal(t, want, gnot(u))
	}
}
