package chit

import (
	"math"
	"testing"
)

func TestPayable(t *testing.T) {
	cases := []struct {
		name                          string
		cumulative, settled, capacity int64
		want                          int64
		err                           error
	}{
		{"first receipt", 1500, 0, 1000000, 1500, nil},
		{"next receipt pays the difference", 2000, 1500, 1000000, 500, nil},
		{"up to the capacity", 1000000, 999999, 1000000, 1, nil},
		{"same total again", 1500, 1500, 1000000, 0, ErrNotIncreasing},
		{"older receipt", 1000, 1500, 1000000, 0, ErrNotIncreasing},
		{"above capacity", 1000001, 0, 1000000, 0, ErrAboveCapacity},
		{"negative total", -1, 0, 1000000, 0, ErrNegativeAmount},
		{"negative capacity", 10, 0, -1, 0, ErrNegativeAmount},
		{"negative settled", 10, -1, 1000000, 0, ErrNegativeSettled},
		{"max values", math.MaxInt64, 0, math.MaxInt64, math.MaxInt64, nil},
	}
	for _, c := range cases {
		got, err := Payable(c.cumulative, c.settled, c.capacity)
		if err != c.err || got != c.want {
			t.Errorf("%s: got (%d, %v), want (%d, %v)", c.name, got, err, c.want, c.err)
		}
	}
}
