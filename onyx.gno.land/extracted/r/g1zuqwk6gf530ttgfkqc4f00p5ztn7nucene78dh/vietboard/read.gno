package vietboard

import "strconv"

// Read-only API. These are plain (non-crossing) functions: any realm or
// MsgRun script can call them and they never mutate state. They return
// values, never pointers into realm storage.

// Info is a copy of a series' metadata.
type Info struct {
	Key, Category, Label, LabelVi, Unit, Source string
	Decimals, Seq, Kept                         int
}

// Has reports whether key is a defined series.
func Has(key string) bool { return getSeries(key) != nil }

// Keys returns the keys of a category ("" for all), in definition order.
func Keys(category string) []string {
	out := []string{}
	for _, k := range order {
		s := getSeries(k)
		if category == "" || s.Category == category {
			out = append(out, k)
		}
	}
	return out
}

// GetInfo returns a series' metadata.
func GetInfo(key string) (Info, bool) {
	s := getSeries(key)
	if s == nil {
		return Info{}, false
	}
	return Info{
		Key: s.Key, Category: s.Category, Label: s.Label, LabelVi: s.LabelVi,
		Unit: s.Unit, Source: s.Source, Decimals: s.Decimals, Seq: s.Seq, Kept: len(s.Points),
	}, true
}

// Latest returns the most recent value of key, the unix time it was
// observed at the source, and whether a value exists.
func Latest(key string) (value int64, at int64, ok bool) {
	s := getSeries(key)
	if s == nil || len(s.Points) == 0 {
		return 0, 0, false
	}
	p := s.Points[len(s.Points)-1]
	return p.Value, p.At, true
}

// Decimals returns the fixed-point decimals of key (0 if unknown).
func Decimals(key string) int {
	s := getSeries(key)
	if s == nil {
		return 0
	}
	return s.Decimals
}

// Seq returns how many points were ever published for key. The latest
// point has sequence number Seq(key); the first one has 1.
func Seq(key string) int {
	s := getSeries(key)
	if s == nil {
		return 0
	}
	return s.Seq
}

// ValueAt returns the point with sequence number seq (1-based). ok is
// false if seq was never published or has rotated out of the window.
func ValueAt(key string, seq int) (value int64, at int64, ok bool) {
	s := getSeries(key)
	if s == nil || seq < 1 || seq > s.Seq {
		return 0, 0, false
	}
	first := s.Seq - len(s.Points) + 1
	if seq < first {
		return 0, 0, false
	}
	p := s.Points[seq-first]
	return p.Value, p.At, true
}

// History returns up to n of the most recent points of key, oldest first
// (n <= 0 means all kept points). The slice is a copy.
func History(key string, n int) []Point {
	s := getSeries(key)
	if s == nil {
		return nil
	}
	pts := s.Points
	if n > 0 && len(pts) > n {
		pts = pts[len(pts)-n:]
	}
	out := make([]Point, len(pts))
	copy(out, pts)
	return out
}

// IsPublisher reports whether addr may publish.
func IsPublisher(addr address) bool { return isPublisher(addr) }

// Admin returns the admin address.
func Admin() address { return admin }

// Stats returns board-wide counters.
func Stats() (seriesCount int, points int, lastAt int64, lastHeight int64) {
	return len(order), totalPoints, lastPublishAt, lastPublishHeight
}

// PremiumBps returns how far the SJC gold bar sell price sits above the
// world gold price converted to VND, in basis points (e.g. 1843 = 18.43%).
func PremiumBps() (bps int64, ok bool) {
	sjc, _, ok1 := Latest(KeySJCBarSell)
	world, _, ok2 := Latest(KeyWorldGoldVnd)
	if !ok1 || !ok2 || world == 0 {
		return 0, false
	}
	return (sjc - world) * 10000 / world, true
}

// Snapshot returns the latest point of every series, one per line, in the
// same "key=value@unix" format Publish accepts. Handy for off-chain
// clients: one query returns the whole board.
func Snapshot() string {
	var out []byte
	for _, k := range order {
		s := getSeries(k)
		if len(s.Points) == 0 {
			continue
		}
		p := s.Points[len(s.Points)-1]
		out = append(out, k...)
		out = append(out, '=')
		out = append(out, strconv.FormatInt(p.Value, 10)...)
		out = append(out, '@')
		out = append(out, strconv.FormatInt(p.At, 10)...)
		out = append(out, '\n')
	}
	return string(out)
}

// Meta returns every series definition, one per line, in the same
// "key|category|decimals|unit|label|labelVi|source" format Define accepts.
func Meta() string {
	var out []byte
	for _, k := range order {
		s := getSeries(k)
		out = append(out, (s.Key + "|" + s.Category + "|" + strconv.Itoa(s.Decimals) + "|" + s.Unit + "|" +
			s.Label + "|" + s.LabelVi + "|" + s.Source + "\n")...)
	}
	return string(out)
}

// HistoryText returns up to n recent points of key (n <= 0: all kept),
// oldest first, one "value@unix" per line.
func HistoryText(key string, n int) string {
	var out []byte
	for _, p := range History(key, n) {
		out = append(out, strconv.FormatInt(p.Value, 10)...)
		out = append(out, '@')
		out = append(out, strconv.FormatInt(p.At, 10)...)
		out = append(out, '\n')
	}
	return string(out)
}
