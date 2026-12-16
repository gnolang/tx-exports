package mview2

import (
	"strconv"
	"strings"

	kit "gno.land/p/g1xf9eym8hxl2rqaypj2chysyq0d362ayvxs087v/michikit/v1"
)

// Read-only JSON for the website and for anyone building on top.
// They return strings, never pointers, so nobody gets a handle to our state.

func HackCount() int { return hacks.Size() }
func CatCount() int  { return cats.Size() }

func GetHack(id int) string { panic("stub") }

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

// CatsOf lists the cats an address owns, from its oldest hackathon on.
// BalanceOf tells how many there are.
func CatsOf(owner address, offset, limit int) string {
	from := owner.String() + "/"
	return list(limit, func(n int, add func(string)) {
		if offset < 0 {
			offset = 0
		}
		owned.Iterate(from, owner.String()+"0", func(key string, _ any) bool { // "0" comes right after "/"
			if offset > 0 {
				offset--
				return false
			}
			id, _ := strconv.Atoi(key[strings.LastIndexByte(key, '/')+1:])
			add(mustCat(id).json())
			n--
			return n == 0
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

// GetFeedback returns what judges marked and wrote about a project, as
// {"notes":[...],"next":"key"}. Ask again with that key until it comes empty.
func GetFeedback(hackID, projectID int, from string) string {
	h := mustHack(hackID)
	next := ""
	notes := list(100, func(n int, add func(string)) {
		next = h.eachNote(projectID, from, 400, func(round, seat, marks int, text string) bool {
			add(`{"round":` + itoa(round) + `,"seat":` + itoa(seat) + `,"marks":` + itoa(marks) + `,"text":` + kit.Quote(text) + `}`)
			n--
			return n == 0
		})
	})
	return `{"notes":` + notes + `,"next":"` + next + `"}`
}

func (h *hack) projectJSON(p *project) string {
	title, about := p.title, p.about
	if p.hidden {
		title, about = "Hidden by the house", ""
	}
	c := mustCat(p.catID)
	return `{"id":` + itoa(p.id) + `,"cat":` + itoa(p.catID) + `,"dna":"` + strconv.FormatUint(c.dna, 10) +
		`","title":` + kit.Quote(title) + `,"about":` + kit.Quote(about) +
		`,"video":` + kit.Quote(p.video) + `,"code":` + kit.Quote(p.code) +
		`,"hidden":` + strconv.FormatBool(p.hidden) + `,"out":` + itoa(p.out) + `,"score":` + itoa(p.score) +
		`,"prize":` + i64(c.prize) + `,"champion":` + strconv.FormatBool(p.id == h.champion) + `}`
}

func (c *cat) json() string {
	h := mustHack(c.hackID)
	t := kit.TraitsOf(c.dna)
	return `{"id":` + itoa(c.id) + `,"hack":` + itoa(c.hackID) + `,"kind":` + itoa(h.kind) + `,"seat":` + itoa(c.seat) +
		`,"owner":` + kit.Quote(ownerOf(c.id).String()) + `,"dna":"` + strconv.FormatUint(c.dna, 10) +
		`","project":` + itoa(c.project) + `,"judged":` + itoa(c.judged) + `,"voted":` + itoa(c.voted) + `,"moves":` + itoa(c.moves) + `,"duels":` + itoa(c.duels) + `,"status":"` + h.status.String() + `"` +
		`,"prize":` + i64(c.prize) + `,"due":` + i64(c.due(h)) + `,"claimed":` + strconv.FormatBool(c.claimed) +
		`,"crown":` + strconv.Itoa(c.crown) + `,"lock":` + kit.Quote(c.lockReason()) +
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

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
