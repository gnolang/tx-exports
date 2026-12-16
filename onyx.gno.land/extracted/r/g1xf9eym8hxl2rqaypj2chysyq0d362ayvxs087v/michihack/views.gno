package michihack

import (
	"strconv"
	"strings"
	"time"
)

// Read-only JSON for the website and for anyone building on top.
// They return strings, never pointers, so nobody gets a handle to our state.

func HackCount() int { return hacks.Size() }
func CatCount() int  { return cats.Size() }

func GetHack(id int) string {
	h := mustHack(id)
	title, about := h.title, h.about
	if h.hidden {
		title, about = "Hidden by the house", ""
	}
	var b strings.Builder
	b.WriteString(`{"id":` + itoa(h.id) +
		`,"title":` + quote(title) + `,"about":` + quote(about) +
		`,"organizer":` + quote(h.organizer.String()) +
		`,"status":"` + h.status.String() +
		`","price":` + i64(h.priceNow()) + `,"basePrice":` + i64(h.price) + `,"step":` + i64(h.step) +
		`,"deposit":` + i64(h.deposit) + `,"feeBps":` + i64(h.feeBps) + `,"pot":` + i64(h.pot) +
		`,"cats":` + itoa(h.cats.Size()) + `,"projects":` + itoa(h.projects.Size()) +
		`,"kind":` + itoa(h.kind) + `,"starts":` + i64(h.starts) + `,"buildEnds":` + i64(h.buildEnds) + `,"slot":` + i64(h.slot) +
		`,"roundStart":` + i64(h.roundStart) + `,"roundEnd":` + i64(h.roundEnd) +
		`,"tie":` + itoa(h.tie) + `,"seats":` + itoa(h.seats) + `,"ballot":` + itoa(h.ballot) +
		`,"round":` + itoa(h.round) + `,"final":` + strconv.FormatBool(h.final) +
		`,"ballots":` + itoa(h.ballots) + `,"alive":` + itoa(aliveCount(h.alive)) +
		`,"champion":` + itoa(h.champion) + `,"now":` + i64(time.Now().Unix()) + `,"sponsors":[`)
	first := true
	h.sponsors.IterateByOffset(0, 50, func(_ string, v any) bool {
		s := v.(*sponsor)
		comma(&b, &first)
		b.WriteString(`{"name":` + quote(s.name) + `,"amount":` + i64(s.amount) + `}`)
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

func GetProjects(hackID, offset, limit int) string {
	h := mustHack(hackID)
	return list(limit, func(n int, add func(string)) {
		h.projects.IterateByOffset(offset, n, func(_ string, v any) bool {
			add(h.projectJSON(v.(*project)))
			return false
		})
	})
}

func GetProject(hackID, projectID int) string {
	h := mustHack(hackID)
	return h.projectJSON(h.project(projectID))
}

func GetCat(id int) string { return mustCat(id).json() }

// GetCats lists the cats of one hackathon in the order they were bought.
func GetCats(hackID, offset, limit int) string {
	h := mustHack(hackID)
	return list(limit, func(n int, add func(string)) {
		h.cats.IterateByOffset(offset, n, func(_ string, v any) bool {
			add(mustCat(v.(int)).json())
			return false
		})
	})
}

// CatsOf scans a page of all cats and returns those an address owns.
func CatsOf(owner address, offset, limit int) string {
	return list(limit, func(n int, add func(string)) {
		cats.IterateByOffset(offset, n, func(_ string, v any) bool {
			if c := v.(*cat); ownerOf(c.id) == owner {
				add(c.json())
			}
			return false
		})
	})
}

// GetAssignment returns the projects a cat has to judge now, in order.
func GetAssignment(catID int) string {
	c := mustCat(catID)
	h := mustHack(c.hackID)
	return list(100, func(_ int, add func(string)) {
		if h.status != judging {
			return
		}
		for _, id := range h.assignment(c) {
			add(h.projectJSON(h.project(id)))
		}
	})
}

// GetFeedback returns what judges marked and wrote about a project.
func GetFeedback(hackID, projectID, offset, limit int) string {
	h := mustHack(hackID)
	return list(limit, func(n int, add func(string)) {
		seen := 0
		h.eachNote(projectID, func(round, seat, marks int, text string) bool {
			if seen++; seen > offset {
				add(`{"round":` + itoa(round) + `,"seat":` + itoa(seat) + `,"marks":` + itoa(marks) + `,"text":` + quote(text) + `}`)
			}
			return seen >= offset+n
		})
	})
}

func (h *hack) projectJSON(p *project) string {
	title, about, video, code := p.title, p.about, p.video, p.code
	if p.hidden {
		title, about, video, code = "Hidden by the house", "", "", ""
	}
	c := mustCat(p.catID)
	return `{"id":` + itoa(p.id) + `,"cat":` + itoa(p.catID) + `,"dna":"` + strconv.FormatUint(c.dna, 10) +
		`","title":` + quote(title) + `,"about":` + quote(about) +
		`,"video":` + quote(video) + `,"code":` + quote(code) +
		`,"out":` + itoa(p.out) + `,"score":` + itoa(p.score) +
		`,"prize":` + i64(c.prize) + `,"champion":` + strconv.FormatBool(p.id == h.champion) + `}`
}

func (c *cat) json() string {
	h := mustHack(c.hackID)
	t := readTraits(c.dna)
	return `{"id":` + itoa(c.id) + `,"hack":` + itoa(c.hackID) + `,"seat":` + itoa(c.seat) +
		`,"owner":` + quote(ownerOf(c.id).String()) + `,"dna":"` + strconv.FormatUint(c.dna, 10) +
		`","project":` + itoa(c.project) + `,"judged":` + itoa(c.judged) + `,"voted":` + itoa(c.voted) +
		`,"prize":` + i64(c.prize) + `,"due":` + i64(c.due(h)) + `,"claimed":` + strconv.FormatBool(c.claimed) +
		`,"crown":` + strconv.FormatBool(c.crown) + `,"lock":` + quote(c.lockReason()) +
		`,"traits":{"fur":` + itoa(t.Fur) + `,"eyes":` + itoa(t.Eyes) + `,"iris":` + itoa(t.Iris) +
		`,"antennae":` + itoa(t.Antennae) + `,"horns":` + itoa(t.Horns) + `,"tentacles":` + itoa(t.Tentacles) +
		`,"sky":` + itoa(t.Sky) + `}}`
}

// list caps every page at 100 items and joins them into a JSON array.
func list(limit int, fill func(n int, add func(string))) string {
	if limit < 1 || limit > 100 {
		limit = 100
	}
	var b strings.Builder
	first := true
	b.WriteByte('[')
	fill(limit, func(item string) {
		comma(&b, &first)
		b.WriteString(item)
	})
	b.WriteByte(']')
	return b.String()
}

func comma(b *strings.Builder, first *bool) {
	if !*first {
		b.WriteByte(',')
	}
	*first = false
}

// quote writes a JSON string in plain ASCII. Query results travel inside a Go
// string literal, whose escapes for unusual characters aren't valid JSON, so
// one odd title could otherwise stop every reader. mustText already rejects
// control characters.
func quote(s string) string {
	plain := true
	for i := 0; i < len(s); i++ {
		if s[i] >= 0x80 || s[i] == '"' || s[i] == '\\' {
			plain = false
			break
		}
	}
	if plain {
		return `"` + s + `"`
	}
	var b strings.Builder
	unit := func(n rune) {
		const hex = "0123456789abcdef"
		b.WriteString(`\u`)
		for shift := 12; shift >= 0; shift -= 4 {
			b.WriteByte(hex[int(n>>uint(shift))&15])
		}
	}
	b.WriteByte('"')
	for _, r := range s {
		switch {
		case r == '"' || r == '\\':
			b.WriteByte('\\')
			b.WriteByte(byte(r))
		case r < 0x80:
			b.WriteByte(byte(r))
		case r < 0x10000:
			unit(r)
		default: // a surrogate pair
			r -= 0x10000
			unit(0xd800 + r>>10)
			unit(0xdc00 + r&0x3ff)
		}
	}
	b.WriteByte('"')
	return b.String()
}

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
