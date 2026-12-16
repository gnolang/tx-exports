package mk11

import (
	"strconv"
	"strings"

)

// Read-only JSON for the website and for anyone building on top.
// They return strings, never pointers, so nobody gets a handle to our state.

func HackCount() int { return hacks.Size() }
func CatCount() int  { return cats.Size() }

func GetHack(id int) string { panic("stub") }

func GetProjects(hackID, offset, limit int) string { panic("stub") }

func GetProject(hackID, projectID int) string { panic("stub") }

func GetCat(id int) string { return mustCat(id).json() }

// GetCats lists the cats of one hackathon in the order they were bought.
func GetCats(hackID, offset, limit int) string { panic("stub") }

// CatsOf lists the cats an address owns, from its oldest hackathon on.
// BalanceOf tells how many there are.
func CatsOf(owner address, offset, limit int) string { panic("stub") }

// GetAssignment returns the projects a cat has to judge now, in order.
func GetAssignment(catID int) string { panic("stub") }

// GetFeedback returns what judges marked and wrote about a project, as
// {"notes":[...],"next":"key"}. Ask again with that key until it comes empty.
func GetFeedback(hackID, projectID int, from string) string { panic("stub") }

func (h *hack) projectJSON(p *project) string { panic("stub") }

func (c *cat) json() string { panic("stub") }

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
