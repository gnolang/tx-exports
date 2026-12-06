package diff

import (
	"strconv"
	"strings"
)

// Hunk is a contiguous group of edits with surrounding context.
// AStart/BStart are 0-based line offsets of the first edit of the hunk
// in a and b; ALen/BLen count the lines the hunk spans in each side.
type Hunk struct {
	AStart, ALen int
	BStart, BLen int
	Edits        []Edit
}

// Hunks groups an edit script into hunks with ctx lines of context.
// Changes separated by at most 2*ctx equal lines share one hunk.
func Hunks(edits []Edit, ctx int) []Hunk {
	if ctx < 0 {
		ctx = 0
	}
	// positions before each edit
	apos := make([]int, len(edits)+1)
	bpos := make([]int, len(edits)+1)
	for i, e := range edits {
		apos[i+1], bpos[i+1] = apos[i], bpos[i]
		if e.Op != Insert {
			apos[i+1]++
		}
		if e.Op != Delete {
			bpos[i+1]++
		}
	}

	var hunks []Hunk
	i := 0
	for i < len(edits) {
		// find next change
		for i < len(edits) && edits[i].Op == Equal {
			i++
		}
		if i >= len(edits) {
			break
		}
		start := i - ctx
		if start < 0 {
			start = 0
		}
		// extend while the gap of equal lines to the next change is <= 2*ctx
		last := i
		j := i + 1
		for j < len(edits) {
			if edits[j].Op != Equal {
				last = j
				j++
				continue
			}
			k := j
			for k < len(edits) && edits[k].Op == Equal {
				k++
			}
			if k < len(edits) && k-j <= 2*ctx {
				j = k
				continue
			}
			break
		}
		end := last + 1 + ctx
		if end > len(edits) {
			end = len(edits)
		}
		h := Hunk{
			AStart: apos[start],
			BStart: bpos[start],
			ALen:   apos[end] - apos[start],
			BLen:   bpos[end] - bpos[start],
			Edits:  edits[start:end],
		}
		hunks = append(hunks, h)
		i = end
	}
	return hunks
}

// Offset shifts hunks computed on sub-slices a[da:], b[db:] back to
// whole-file line numbers (Edit.A / Edit.B included). Redline diffs only
// the chunks that differ between two versions and calls Offset with the
// number of lines in the shared leading chunks.
func Offset(hunks []Hunk, da, db int) []Hunk {
	out := make([]Hunk, len(hunks))
	for i, h := range hunks {
		h.AStart += da
		h.BStart += db
		es := make([]Edit, len(h.Edits))
		for j, e := range h.Edits {
			if e.A >= 0 {
				e.A += da
			}
			if e.B >= 0 {
				e.B += db
			}
			es[j] = e
		}
		h.Edits = es
		out[i] = h
	}
	return out
}

// Header returns the "@@ -a,b +c,d @@" line (1-based starts, GNU style:
// a zero-length side reports the line before the hunk).
func (h Hunk) Header() string {
	as, bs := h.AStart+1, h.BStart+1
	if h.ALen == 0 {
		as = h.AStart
	}
	if h.BLen == 0 {
		bs = h.BStart
	}
	return "@@ -" + strconv.Itoa(as) + "," + strconv.Itoa(h.ALen) +
		" +" + strconv.Itoa(bs) + "," + strconv.Itoa(h.BLen) + " @@"
}

// Unified renders hunks in unified-diff body format (no file headers).
func Unified(hunks []Hunk) string {
	var sb strings.Builder
	for _, h := range hunks {
		sb.WriteString(h.Header())
		sb.WriteByte('\n')
		for _, e := range h.Edits {
			sb.WriteString(e.Op.String())
			sb.WriteString(e.Text)
			sb.WriteByte('\n')
		}
	}
	return sb.String()
}
