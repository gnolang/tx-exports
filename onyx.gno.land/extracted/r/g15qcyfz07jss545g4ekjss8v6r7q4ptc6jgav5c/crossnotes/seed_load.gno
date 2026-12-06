package crossnotes

import (
	"math"
	"strconv"
	"strings"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/bridging"
)

// Seeded notes come from data/build_seed.py (X's public data). seedData has one note
// per line, tab separated, lines sorted by note ID:
// noteID tweetID xStatus calibrate helpfulBins unhelpfulBins text
// Texts are JSON-safe by construction (no quotes, backslashes, angle brackets or control
// characters). seedTotals holds each note's five rating totals (N, SX, SXX, SY, SXY) as
// 5 big-endian float64s in hex, in the same order, so scoring never parses text and the
// realm stores only line offsets.

var seedOff []int // start of each line in seedData, plus one past the end

func indexSeed() {
	seedOff = append(seedOff, 0)
	for i := 0; i < len(seedData); i++ {
		if seedData[i] == '\n' {
			seedOff = append(seedOff, i+1)
		}
	}
	if len(seedTotals) != 80*seedCount() {
		panic("crossnotes: seed totals do not match seed lines")
	}
}

func seedCount() int { return len(seedOff) - 1 }

func seedLine(i int) string { return seedData[seedOff[i] : seedOff[i+1]-1] }

// seedIndex finds a seeded note by binary search (-1 if it is not seeded).
func seedIndex(id string) int {
	lo, hi := 0, seedCount()
	for lo < hi {
		mid := (lo + hi) / 2
		line := seedLine(mid)
		key := line[:strings.IndexByte(line, '\t')]
		if key == id {
			return mid
		}
		if key < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return -1
}

// seedSums decodes the five totals of seeded note i.
func seedSums(i int) bridging.Sums {
	var v [5]float64
	for k := 0; k < 5; k++ {
		var u uint64
		for _, c := range seedTotals[i*80+k*16 : i*80+k*16+16] {
			d := uint64(c - '0')
			if c >= 'a' {
				d = uint64(c-'a') + 10
			}
			u = u<<4 | d
		}
		v[k] = math.Float64frombits(u)
	}
	return bridging.Sums{N: int(v[0]), SX: v[1], SXX: v[2], SY: v[3], SXY: v[4]}
}

func parseSeed(line string) *Note {
	f := strings.Split(line, "\t")
	if len(f) != 7 {
		panic("crossnotes: bad seed line: " + line)
	}
	n := &Note{
		ID:        f[0],
		PostURL:   "https://x.com/i/status/" + f[1],
		XStatus:   f[2],
		Calibrate: f[3] == "1",
		Seeded:    true,
		Text:      f[6],
	}
	bins(f[4], &n.Helpful)
	bins(f[5], &n.Unhelpful)
	return n
}

func atoi(s string) int {
	v, err := strconv.Atoi(s)
	if err != nil {
		panic(err)
	}
	return v
}


func bins(s string, dst *[Bins]int) {
	parts := strings.Split(s, ",")
	if len(parts) != Bins {
		panic("crossnotes: bad bins " + s)
	}
	for i, p := range parts {
		dst[i] = atoi(p)
	}
}
