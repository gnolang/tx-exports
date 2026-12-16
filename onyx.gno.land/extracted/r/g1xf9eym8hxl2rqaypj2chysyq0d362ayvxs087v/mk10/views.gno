package mk10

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
func list(limit int, fill func(n int, add func(string))) string { panic("stub") }

func comma(b *strings.Builder, first *bool) { panic("stub") }

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
