// Package flickerloop3 is a tavern wall of tiny looping films, drawn in ASCII
// and kept on-chain.
//
// Anyone can make a loop frame by frame, or open a "jam": an exquisite-corpse
// round where every frame is drawn by a different address and nobody sees the
// whole film until the last slot is filled. The gallery plays each loop by
// block height, so every refresh of the realm page shows the next frame.
// Finished loops can be minted as GRC721 tokens that record their artists.
package flickerloop3

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Limits. They keep every frame readable in gnoweb and every transaction cheap.
const (
	MaxWidth     = 48  // characters per row
	MaxHeight    = 16  // rows per frame
	MinFrames    = 2   // a loop needs at least two frames to move
	MaxFrames    = 24  // frames per loop, also the maximum jam size
	MaxTitleLen  = 48  // characters
	MaxPromptLen = 120 // characters, jams only
	MinFPS       = 1
	MaxFPS       = 24
	MinSlots     = 2
	MaxSlots     = MaxFrames
)

// Kind tells a solo loop from a collaborative jam.
type Kind int

const (
	KindSolo Kind = iota
	KindJam
)

func (k Kind) String() string {
	if k == KindJam {
		return "jam"
	}
	return "solo"
}

// loop is one animation. It is unexported on purpose: no other realm ever gets
// a pointer to it, so all writes go through this realm's crossing functions.
type loop struct {
	id          int
	kind        Kind
	title       string
	prompt      string // jams only
	creator     address
	width       int
	height      int
	fps         int
	frames      []string  // normalized, padded to width x height; "" = empty jam slot
	artists     []address // who drew frames[i]
	published   bool      // solo: Publish was called; jam: every slot is filled
	createdAt   int64
	publishedAt int64
	applause    int
	applauders  *avl.Tree // address -> true
	slotOwners  *avl.Tree // jams: address -> slot index
	minted      bool
}

var (
	nextID   int
	loops    = avl.NewTree() // idKey -> *loop, every loop
	gallery  = avl.NewTree() // idKey -> *loop, published loops only
	openJams = avl.NewTree() // idKey -> *loop, jams still taking frames
	ranking  = avl.NewTree() // rankKey -> *loop, published loops by applause
)

func idKey(id int) string { return padInt(id, 10) }

// rankKey sorts by applause (high first), then by id (old first).
func rankKey(l *loop) string {
	return padInt(999999999-l.applause, 9) + ":" + idKey(l.id)
}

func padInt(n, width int) string {
	s := strconv.Itoa(n)
	for len(s) < width {
		s = "0" + s
	}
	return s
}

func getLoop(id int) *loop {
	v := loops.Get(idKey(id))
	if v == nil {
		panic(ufmt.Sprintf("flickerloop: loop %d not found", id))
	}
	return v.(*loop)
}

func (l *loop) filledCount() int {
	n := 0
	for _, f := range l.frames {
		if f != "" {
			n++
		}
	}
	return n
}

// contributors lists each distinct artist once, in frame order.
func (l *loop) contributors() []address {
	seen := map[address]bool{}
	out := []address{}
	for _, a := range l.artists {
		if a == "" || seen[a] {
			continue
		}
		seen[a] = true
		out = append(out, a)
	}
	return out
}

// frameIndexAt returns the frame shown at a given block height. A loop starts
// on frame 0 at the block it was published and advances one frame per block.
func (l *loop) frameIndexAt(height int64) int {
	n := int64(len(l.frames))
	if n == 0 {
		return 0
	}
	d := height - l.publishedAt
	if d < 0 {
		d = 0
	}
	return int(d % n)
}

func (l *loop) markPublished(height int64) {
	l.published = true
	l.publishedAt = height
	gallery.Set(idKey(l.id), l)
	ranking.Set(rankKey(l), l)
}

// ---- validation ----

func validateTitle(title string) string {
	t := strings.TrimSpace(title)
	if t == "" {
		panic("flickerloop: title is empty")
	}
	if len(t) > MaxTitleLen {
		panic(ufmt.Sprintf("flickerloop: title is %d characters, max %d", len(t), MaxTitleLen))
	}
	assertPrintable("title", t)
	return t
}

func validatePrompt(prompt string) string {
	p := strings.TrimSpace(prompt)
	if len(p) > MaxPromptLen {
		panic(ufmt.Sprintf("flickerloop: prompt is %d characters, max %d", len(p), MaxPromptLen))
	}
	assertPrintable("prompt", p)
	return p
}

func validateSize(width, height, fps int) {
	if width < 1 || width > MaxWidth {
		panic(ufmt.Sprintf("flickerloop: width must be 1-%d", MaxWidth))
	}
	if height < 1 || height > MaxHeight {
		panic(ufmt.Sprintf("flickerloop: height must be 1-%d", MaxHeight))
	}
	if fps < MinFPS || fps > MaxFPS {
		panic(ufmt.Sprintf("flickerloop: fps must be %d-%d", MinFPS, MaxFPS))
	}
}

func assertPrintable(field, s string) {
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < 0x20 || c > 0x7e {
			panic(ufmt.Sprintf("flickerloop: %s has a non-printable or non-ASCII byte at %d", field, i))
		}
	}
}

// normalizeFrame checks a raw frame and returns it padded to exactly
// width x height. Rows are separated by a newline; the two characters \n are
// accepted too, so frames can be typed on one line in gnokey. Allowed
// characters are printable ASCII (space to ~) except the backtick, which would
// break the code block the frame is shown in. Trailing spaces and trailing
// empty rows are dropped before the size check.
func normalizeFrame(raw string, width, height int) string {
	s := strings.ReplaceAll(raw, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\\n", "\n")
	s = strings.TrimRight(s, "\n ")
	if strings.TrimSpace(s) == "" {
		panic("flickerloop: frame is empty")
	}
	rows := strings.Split(s, "\n")
	if len(rows) > height {
		panic(ufmt.Sprintf("flickerloop: frame has %d rows, this loop allows %d", len(rows), height))
	}
	for i, row := range rows {
		row = strings.TrimRight(row, " ")
		if len(row) > width {
			panic(ufmt.Sprintf("flickerloop: row %d is %d characters wide, this loop allows %d", i+1, len(row), width))
		}
		for j := 0; j < len(row); j++ {
			c := row[j]
			if c < 0x20 || c > 0x7e {
				panic(ufmt.Sprintf("flickerloop: row %d has a non-printable or non-ASCII byte at column %d", i+1, j+1))
			}
			if c == '`' {
				panic(ufmt.Sprintf("flickerloop: row %d uses a backtick, which is not allowed", i+1))
			}
		}
		rows[i] = row + strings.Repeat(" ", width-len(row))
	}
	for len(rows) < height {
		rows = append(rows, strings.Repeat(" ", width))
	}
	return strings.Join(rows, "\n")
}
