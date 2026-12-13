// Package orchard is the Orchard world's rules: a hillside of mounds joined by
// footpaths, a stream, a seed bag, and an almanac of weather that every pair can read.
// Nothing is hidden. Two players plant one tree each per season for eight seasons,
// and the harvest is the score.
package orchard

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/tier/v1"
)

var (
	frostPlaces   = []string{"Cold Hollow", "the High Meadow", "Rook Hill", "the Shaded Dip", "Ash Rise"}
	floodPlaces   = []string{"the Lower Ford", "Mill Bend", "Willow Reach", "the Shallows"}
	droughtPlaces = []string{"the Upper Run", "Stony Bend", "Heron Reach", "the Long Straight"}
)

// Weather is one season's almanac entry. Hits are the mounds it reaches.
type Weather struct {
	Kind  int
	Place string
	Hits  []int
}

// Hillside is one run's ground. Mounds sit on a Cols by Rows lattice with a few
// slots left empty. Footpaths join lattice neighbours, so a mound's neighbours are
// the mounds up, down, left and right of it. The stream crosses each column between
// two rows, and the mounds on either side of it there are by the stream.
type Hillside struct {
	Cols    int
	Rows    int
	Slots   []int // lattice slot of each mound, row*Cols+col, in reading order
	Nudge   []int // 0 to 63 per mound, only for drawing: x is n%8 and y is n/8
	Adj     [][]int
	Wet     []bool
	Stream  []int // per column, the stream runs above row Stream[c]
	Weather []Weather
	Deck    []int
}

// Version is the hex SHA-256 of the generator version and the tier table.
func Version() string {
	var b strings.Builder
	b.WriteString("relay-worlds/orchard/v1\n")
	b.WriteString(strconv.Itoa(GeneratorVersion))
	for _, id := range []string{tier.Gentle, tier.Standard, tier.Hard} {
		s := boundsOf(id)
		b.WriteString("\n" + id + " " + strconv.Itoa(s.cols) + " " + strconv.Itoa(s.rows) + " " + strconv.Itoa(s.holes) + " " + strconv.Itoa(s.budget))
		for _, w := range s.weather {
			b.WriteString(" " + strconv.Itoa(w))
		}
	}
	sum := sha256.Sum256([]byte(b.String()))
	return hex.EncodeToString(sum[:])
}

// Generate draws a hillside from the run's seed. It retries with a counter until
// every mound has a footpath, at least four mounds are by the stream, and every
// season's weather mostly reaches mounds no earlier weather of its kind reached.
func Generate(seed []byte, tierID string) Hillside {
	spec := boundsOf(tierID)
	for counter := 0; counter < tries; counter++ {
		if h, ok := construct(seed, counter, spec); ok {
			return h
		}
	}
	panic("The hillside could not be drawn.")
}

func construct(seed []byte, counter int, spec bounds) (Hillside, bool) {
	mixed := make([]byte, 0, len(seed)+1)
	mixed = append(mixed, seed...)
	mixed = append(mixed, byte(counter))
	sum := sha256.Sum256(mixed)
	r := stream{buf: append([]byte{}, sum[:]...)}

	h := Hillside{Cols: spec.cols, Rows: spec.rows}
	h.Stream = make([]int, spec.cols)
	at := 1 + r.pull(spec.rows-1)
	for c := 0; c < spec.cols; c++ {
		if c > 0 {
			at += r.pull(3) - 1
			if at < 1 {
				at = 1
			}
			if at > spec.rows-1 {
				at = spec.rows - 1
			}
		}
		h.Stream[c] = at
	}

	slots := spec.cols * spec.rows
	hole := make([]bool, slots)
	for made := 0; made < spec.holes; {
		s := r.pull(slots)
		if !hole[s] {
			hole[s] = true
			made++
		}
	}
	index := make([]int, slots)
	for s := 0; s < slots; s++ {
		index[s] = -1
		if hole[s] {
			continue
		}
		index[s] = len(h.Slots)
		h.Slots = append(h.Slots, s)
		h.Nudge = append(h.Nudge, r.pull(64))
		c, row := s%spec.cols, s/spec.cols
		h.Wet = append(h.Wet, row == h.Stream[c]-1 || row == h.Stream[c])
	}
	n := len(h.Slots)
	h.Adj = make([][]int, n)
	for i, s := range h.Slots {
		c, row := s%spec.cols, s/spec.cols
		if c+1 < spec.cols && index[s+1] >= 0 {
			j := index[s+1]
			h.Adj[i] = append(h.Adj[i], j)
			h.Adj[j] = append(h.Adj[j], i)
		}
		if row+1 < spec.rows && index[s+spec.cols] >= 0 {
			j := index[s+spec.cols]
			h.Adj[i] = append(h.Adj[i], j)
			h.Adj[j] = append(h.Adj[j], i)
		}
	}
	wet := 0
	for i := 0; i < n; i++ {
		if len(h.Adj[i]) == 0 {
			return Hillside{}, false
		}
		if h.Wet[i] {
			wet++
		}
	}
	if wet < 4 {
		return Hillside{}, false
	}

	kinds := append([]int{}, spec.weather...)
	for i := len(kinds) - 1; i > 0; i-- {
		j := r.pull(i + 1)
		kinds[i], kinds[j] = kinds[j], kinds[i]
	}
	used := map[int]int{}
	offset := map[int]int{Frost: r.pull(len(frostPlaces)), Flood: r.pull(len(floodPlaces)), Drought: r.pull(len(droughtPlaces))}
	// Every weather reaches at least two mounds, and at least half its mounds, that no
	// earlier weather of its kind reached. A flood or a drought does not count a mound
	// an earlier drought has dried, since neither does anything there.
	struck := map[int]map[int]bool{Frost: {}, Flood: {}, Drought: {}}
	h.Weather = []Weather{{Kind: Fair}}
	for _, kind := range kinds {
		if kind == Fair {
			h.Weather = append(h.Weather, Weather{Kind: Fair})
			continue
		}
		var hits []int
		ok := false
		for attempt := 0; attempt < zoneTries && !ok; attempt++ {
			hits = zone(h, kind, &r)
			fresh := 0
			for _, i := range hits {
				if !struck[kind][i] && (kind == Frost || !struck[Drought][i]) {
					fresh++
				}
			}
			ok = fresh >= 2 && fresh*2 >= len(hits)
		}
		if !ok {
			return Hillside{}, false
		}
		for _, i := range hits {
			struck[kind][i] = true
		}
		names := placesOf(kind)
		h.Weather = append(h.Weather, Weather{Kind: kind, Place: names[(offset[kind]+used[kind])%len(names)], Hits: hits})
		used[kind]++
	}

	h.Deck = deck()
	for i := len(h.Deck) - 1; i > 0; i-- {
		j := r.pull(i + 1)
		h.Deck[i], h.Deck[j] = h.Deck[j], h.Deck[i]
	}
	return h, true
}

// zone is where one weather lands. Frost covers a mound and the mounds around it,
// diagonals included. A flood or a drought covers the stream's mounds in three columns.
func zone(h Hillside, kind int, r *stream) []int {
	hits := []int{}
	if kind == Frost {
		center := h.Slots[r.pull(len(h.Slots))]
		cc, cr := center%h.Cols, center/h.Cols
		for i, s := range h.Slots {
			if abs(s%h.Cols-cc) <= 1 && abs(s/h.Cols-cr) <= 1 {
				hits = append(hits, i)
			}
		}
		return hits
	}
	col := r.pull(h.Cols)
	for i, s := range h.Slots {
		if h.Wet[i] && abs(s%h.Cols-col) <= 1 {
			hits = append(hits, i)
		}
	}
	return hits
}

func placesOf(kind int) []string {
	switch kind {
	case Frost:
		return frostPlaces
	case Flood:
		return floodPlaces
	default:
		return droughtPlaces
	}
}

// Describe is the fixture line: lattice, stream, slots, wet mounds, weather, and deck.
func Describe(h Hillside) string {
	var b strings.Builder
	b.WriteString(strconv.Itoa(h.Cols) + "x" + strconv.Itoa(h.Rows) + "|")
	for _, s := range h.Stream {
		b.WriteString(strconv.Itoa(s))
	}
	b.WriteString("|")
	for i, s := range h.Slots {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(strconv.Itoa(s))
		if h.Wet[i] {
			b.WriteString("w")
		}
	}
	b.WriteString("|")
	for i, w := range h.Weather {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(WeatherName(w.Kind))
		for _, hit := range w.Hits {
			b.WriteString(":" + strconv.Itoa(hit))
		}
	}
	b.WriteString("|")
	for _, k := range h.Deck {
		b.WriteString(TreeName(k)[:1])
	}
	return b.String()
}

type stream struct {
	buf []byte
	off int
}

func (s *stream) pull(mod int) int {
	if s.off+4 > len(s.buf) {
		sum := sha256.Sum256(s.buf)
		s.buf = append([]byte{}, sum[:]...)
		s.off = 0
	}
	draw := uint32(s.buf[s.off])<<24 | uint32(s.buf[s.off+1])<<16 | uint32(s.buf[s.off+2])<<8 | uint32(s.buf[s.off+3])
	s.off += 4
	return int(draw % uint32(mod))
}

func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}
