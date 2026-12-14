package kitty

import (
	"strconv"
	"strings"
)

// tagOf returns the first #tag in a note (lowercased, a-z 0-9 - _), or "".
func tagOf(note string) string {
	for _, w := range strings.Fields(note) {
		if len(w) < 2 || w[0] != '#' {
			continue
		}
		t := strings.ToLower(w[1:])
		end := 0
		for end < len(t) {
			c := t[end]
			if (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' {
				end++
				continue
			}
			break
		}
		if end > 0 {
			if end > 20 {
				end = 20
			}
			return t[:end]
		}
	}
	return ""
}

type tagTotal struct {
	Tag    string
	Amount int64
	Count  int
}

type kittyStats struct {
	Paid, Share map[address]int64
	Expenses    int
	Total       int64
	Biggest     *Event
	Tags        []tagTotal // largest first; untagged spending has Tag ""
}

// stats walks the log once and sums everything the kitty page shows.
func (k *Kitty) stats() kittyStats {
	s := kittyStats{Paid: map[address]int64{}, Share: map[address]int64{}}
	byTag := map[string]*tagTotal{}
	order := []string{}
	k.eachEvent(false, func(e *Event) bool {
		if e.Kind != KindExpense || k.voidOf(e.ID) != 0 {
			return true
		}
		s.Expenses++
		s.Total += e.Amount
		for _, p := range e.Payers() {
			s.Paid[p.Member] += p.Amount
		}
		for i, a := range e.SharedBy {
			s.Share[a] += e.ShareAmt[i]
		}
		if s.Biggest == nil || e.Amount > s.Biggest.Amount {
			s.Biggest = e
		}
		t := tagOf(e.Note) // "" for untagged
		tt, ok := byTag[t]
		if !ok {
			tt = &tagTotal{Tag: t}
			byTag[t] = tt
			order = append(order, t)
		}
		tt.Amount += e.Amount
		tt.Count++
		return true
	})
	for _, t := range order {
		s.Tags = append(s.Tags, *byTag[t])
	}
	// Insertion sort, largest first, then by tag.
	for i := 1; i < len(s.Tags); i++ {
		for j := i; j > 0 && lessTag(s.Tags[j], s.Tags[j-1]); j-- {
			s.Tags[j], s.Tags[j-1] = s.Tags[j-1], s.Tags[j]
		}
	}
	return s
}

func lessTag(a, b tagTotal) bool {
	if a.Amount != b.Amount {
		return a.Amount > b.Amount
	}
	return a.Tag < b.Tag
}

// tagLabel is how a tag is shown: "#food", or "untagged".
func tagLabel(tag string) string {
	if tag == "" {
		return "untagged"
	}
	return tagEmoji(tag) + "#" + tag
}

// percent returns part/total as a whole percentage string ("42%"), in
// [0, 100].
func percent(part, total int64) string {
	if part > total {
		part = total
	}
	return strconv.FormatInt(ratio(part, total), 10) + "%"
}

// ratio is part/total in whole percent, rounded, not capped (at most 999).
// Large values are scaled down first so part*100 cannot overflow.
func ratio(part, total int64) int64 {
	if total <= 0 || part <= 0 {
		return 0
	}
	for total > maxInt64/200 || part > maxInt64/200 {
		part /= 10
		total /= 10
	}
	if total == 0 || part/total >= 10 {
		return 999
	}
	return (part*100 + total/2) / total
}

// barWidth scales v (0 <= v <= max) to at most full pixels. When v*full
// could overflow, it divides before multiplying.
func barWidth(v, max int64, full int) int {
	if max <= 0 || v <= 0 {
		return 0
	}
	if v > max {
		v = max
	}
	if max <= maxInt64/int64(full) {
		return int(v * int64(full) / max)
	}
	q := max / int64(full)
	if q == 0 {
		q = 1
	}
	w := v / q
	if w > int64(full) {
		w = int64(full)
	}
	return int(w)
}
