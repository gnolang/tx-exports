package orchard

import "strconv"

// Garden is what has happened on a hillside: the tree on each mound, the stream
// stretches a drought has dried, and the cherries frost has bitten.
type Garden struct {
	Planted  []int
	Dried    []bool
	Frostbit []bool
}

// NewGarden is an empty garden for h.
func NewGarden(h Hillside) Garden {
	n := len(h.Slots)
	return Garden{Planted: make([]int, n), Dried: make([]bool, n), Frostbit: make([]bool, n)}
}

// ByStream reports a mound beside running water.
func ByStream(h Hillside, g Garden, i int) bool { return h.Wet[i] && !g.Dried[i] }

// Grown is what each mound yields now, and -1 for an empty mound.
//   - An apple grows 3 by the stream and 1 elsewhere.
//   - A cherry grows 1 for each planted neighbour, halved for good once frost bites it.
//   - A pine grows 4 with no planted neighbour, otherwise 1.
//   - A hive grows nothing. Apples and cherries next to a hive grow double.
func Grown(h Hillside, g Garden) []int {
	out := make([]int, len(h.Slots))
	for i, kind := range g.Planted {
		if kind == Empty {
			out[i] = -1
			continue
		}
		near, hive := 0, false
		for _, j := range h.Adj[i] {
			if g.Planted[j] != Empty {
				near++
			}
			if g.Planted[j] == Hive {
				hive = true
			}
		}
		s := 0
		switch kind {
		case Apple:
			s = 1
			if ByStream(h, g, i) {
				s = 3
			}
		case Cherry:
			s = near
			if g.Frostbit[i] {
				s = s / 2
			}
		case Pine:
			s = 1
			if near == 0 {
				s = 4
			}
		}
		if hive && (kind == Apple || kind == Cherry) {
			s *= 2
		}
		out[i] = s
	}
	return out
}

// Total is the harvest: everything the hillside yields now.
func Total(h Hillside, g Garden) int {
	sum := 0
	for _, v := range Grown(h, g) {
		if v > 0 {
			sum += v
		}
	}
	return sum
}

// SeatFor is the seat that plants at a 0-based planting. Odd seasons start with
// seat a and even seasons with seat b, so each seat plants first four times.
func SeatFor(turn int) string {
	season := turn/2 + 1
	first, second := "a", "b"
	if season%2 == 0 {
		first, second = "b", "a"
	}
	if turn%2 == 0 {
		return first
	}
	return second
}

// Strike applies the weather at the end of a 1-based season and returns what happened.
//   - Frost halves every cherry in its zone for good, unless a pine stands next to it.
//   - A flood washes away every hive by running water in its zone. The mound is free again.
//   - A drought dries its stretch of the stream for good.
func Strike(h Hillside, g *Garden, season int) string {
	w := h.Weather[season-1]
	switch w.Kind {
	case Frost:
		bit, safe := 0, 0
		for _, i := range w.Hits {
			if g.Planted[i] != Cherry || g.Frostbit[i] {
				continue
			}
			if nextTo(h, *g, i, Pine) {
				safe++
				continue
			}
			g.Frostbit[i] = true
			bit++
		}
		text := "Frost settled on " + w.Place + "."
		if bit == 0 && safe == 0 {
			return text + " No cherries were there to harm."
		}
		if bit > 0 {
			text += " " + count(bit, "cherry", "cherries") + " lost half " + pick(bit, "its", "their") + " cherries."
		}
		if safe > 0 {
			text += " " + count(safe, "cherry was", "cherries were") + " sheltered by a pine."
		}
		return text
	case Flood:
		gone := 0
		for _, i := range w.Hits {
			if g.Planted[i] == Hive && ByStream(h, *g, i) {
				g.Planted[i] = Empty
				gone++
			}
		}
		if gone == 0 {
			return "The stream flooded at " + w.Place + ". No hives were in its way."
		}
		return "The stream flooded at " + w.Place + ". " + count(gone, "hive was", "hives were") + " washed away."
	case Drought:
		dry := 0
		for _, i := range w.Hits {
			if !g.Dried[i] {
				g.Dried[i] = true
				dry++
			}
		}
		return "Drought dried the stream at " + w.Place + ". " + count(dry, "mound is", "mounds are") + " no longer by the stream."
	default:
		return "Fair weather. The hillside rested."
	}
}

func nextTo(h Hillside, g Garden, i, kind int) bool {
	for _, j := range h.Adj[i] {
		if g.Planted[j] == kind {
			return true
		}
	}
	return false
}

func count(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func pick(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}
