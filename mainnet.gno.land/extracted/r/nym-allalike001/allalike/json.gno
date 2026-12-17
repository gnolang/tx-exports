package allalike

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/nym-allalike001/atlas"
	"gno.land/p/nym-allalike001/zm"
)

// These functions return JSON for programs. Call them with vm/qeval; they
// read and never write.

// Shelf lists up to n stories, at most 50, starting with story from.
func Shelf(from, n int) string {
	if from < 1 {
		from = 1
	}
	if n > 50 {
		n = 50
	}
	var list []string
	for i := from - 1; i >= 0 && i < len(stories) && len(list) < n; i++ {
		s := stories[i]
		list = append(list, object(
			field("id", s.ID), text("title", s.Title), text("author", s.Author), text("licence", s.Licence),
			text("blurb", s.Blurb), field("max", s.Max), text("sha256", s.Sum), field("size", len(s.data)),
			field("root", s.root.ID), field("best", s.best.ID), field("bestScore", s.best.Score),
			field("positions", s.positions), field("rooms", s.found), field("finished", s.finished),
		))
	}
	return "[" + strings.Join(list, ",") + "]"
}

// Check says whether Play(from, moves) would keep a position, without keeping
// it: {"ok":true,"turns":n} or {"ok":false,"why":"..."}. The guest key asks
// before it signs, so a mistake costs nobody a fee.
func Check(from int, moves string) (out string) {
	defer func() {
		if r := recover(); r != nil {
			why, _ := r.(string)
			out = object(`"ok":false`, text("why", why))
		}
	}()
	p := position(from)
	list := split(moves)
	if len(list) == 0 {
		panic("no moves")
	}
	m, turns := play(p, list)
	if m.Status() == zm.Failed {
		panic("the story broke at move " + strconv.Itoa(len(turns)) + ": " + m.Err())
	}
	if len(turns) < len(list) {
		panic("the story ends after move " + strconv.Itoa(len(turns)))
	}
	return object(`"ok":true`, field("turns", len(turns)))
}

// File returns up to 24,000 bytes of a story file from offset, in base64.
func File(id, offset int) string {
	d := story(id).data
	if offset < 0 || offset >= len(d) {
		return ""
	}
	d = d[offset:]
	if len(d) > 24000 {
		d = d[:24000]
	}
	return base64.StdEncoding.EncodeToString(d)
}

// At describes position id and includes the snapshot a machine can Restore.
func At(id int) string {
	p := position(id)
	var next []string
	for q := p.child; q != nil && len(next) < 100; q = q.older {
		next = append(next, q.brief())
	}
	return object(
		`"position":`+p.brief(), field("story", p.Story.ID), text("said", p.Said),
		text("save", base64.StdEncoding.EncodeToString([]byte(p.save))), `"next":[`+strings.Join(next, ",")+"]",
	)
}

// Line lists the positions from the root of a story to position id.
func Line(id int) string {
	var list []string
	for p := position(id); p != nil; p = p.Parent {
		list = append([]string{p.brief()}, list...)
	}
	return "[" + strings.Join(list, ",") + "]"
}

// Tree lists up to n positions, at most 500, of a story numbered after id.
func Tree(storyID, after, n int) string {
	story(storyID)
	if n > 500 {
		n = 500
	}
	var list []string
	byStory.Iterate(key(storyID)+key(after+1), key(storyID+1), func(_ string, v any) bool {
		list = append(list, v.(*Position).brief())
		return len(list) >= n
	})
	return "[" + strings.Join(list, ",") + "]"
}

// Map lists the rooms found in a story, the first one first, with the cell
// of the grid each has on the map.
func Map(storyID int) string {
	s := story(storyID)
	spots := atlas.Layout(s.atlas())
	var list []string
	s.eachRoom(func(r *Room) {
		var wall []string
		from := 0
		if len(r.notes) > 10 {
			from = len(r.notes) - 10
		}
		for _, n := range r.notes[from:] {
			wall = append(wall, object(field("id", n.ID), text("text", n.Text), text("by", n.By.String()), text("name", n.Signed), field("at", n.At)))
		}
		list = append(list, object(field("id", r.Object), text("name", r.Name), text("exits", r.Exits),
			field("x", spots[len(list)].X), field("y", spots[len(list)].Y),
			text("by", r.By.String()), text("signed", r.Signed), `"notes":[`+strings.Join(wall, ",")+"]"))
	})
	return "[" + strings.Join(list, ",") + "]"
}

func (p *Position) brief() string {
	parent := 0
	if p.Parent != nil {
		parent = p.Parent.ID
	}
	return object(field("id", p.ID), field("parent", parent), text("moves", p.Moves), field("turns", p.Turns),
		field("score", p.Score), field("room", p.Room), `"over":`+strconv.FormatBool(p.Over),
		text("by", p.By.String()), text("name", p.Name), `"height":`+strconv.FormatInt(p.Height, 10))
}

func object(fields ...string) string { return "{" + strings.Join(fields, ",") + "}" }

func field(name string, v int) string { return `"` + name + `":` + strconv.Itoa(v) }

func text(name, v string) string { return `"` + name + `":` + quote(v) }

// quote writes s as a JSON string.
func quote(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			b.WriteByte('\\')
			b.WriteByte(c)
		case c == '\n':
			b.WriteString(`\n`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte("0123456789abcdef"[c>>4])
			b.WriteByte("0123456789abcdef"[c&15])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
