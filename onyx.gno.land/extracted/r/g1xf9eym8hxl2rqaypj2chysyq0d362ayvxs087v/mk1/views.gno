package mk1

import (
	"strconv"
	"strings"
	"time"

	kit "gno.land/p/g1xf9eym8hxl2rqaypj2chysyq0d362ayvxs087v/michikit/v1"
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
		`,"title":` + kit.Quote(title) + `,"about":` + kit.Quote(about) +
		`,"organizer":` + kit.Quote(h.organizer.String()) +
		`,"status":"` + h.status.String() +
		`","price":` + i64(h.priceNow()) + `,"basePrice":` + i64(h.price) + `,"step":` + i64(h.step) +
		`,"deposit":` + i64(h.deposit) + `,"feeBps":` + i64(h.feeBps) + `,"pot":` + i64(h.pot) +
		`,"cats":` + itoa(h.cats.Size()) + `,"projects":` + itoa(h.projects.Size()) +
		`,"kind":` + itoa(h.kind) + `,"kings":` + strconv.FormatBool(h.kings != nil) + `,"starts":` + i64(h.starts) + `,"buildEnds":` + i64(h.buildEnds) + `,"slot":` + i64(h.slot) +
		`,"roundStart":` + i64(h.roundStart) + `,"roundEnd":` + i64(h.roundEnd) +
		`,"tie":` + itoa(h.tie) + `,"seats":` + itoa(h.seats) + `,"ballot":` + itoa(h.ballot) +
		`,"round":` + itoa(h.round) + `,"final":` + strconv.FormatBool(h.final) +
		`,"ballots":` + itoa(h.ballots) + `,"alive":` + itoa(aliveCount(h.alive)) +
		`,"champion":` + itoa(h.champion) + `,"now":` + i64(time.Now().Unix()) + `,"sponsors":[`)
	first := true
	h.sponsors.IterateByOffset(0, 50, func(_ string, v any) bool {
		s := v.(*sponsor)
		comma(&b, &first)
		b.WriteString(`{"name":` + kit.Quote(s.shown()) + `,"amount":` + i64(s.amount) + `,"refunded":` + strconv.FormatBool(s.refunded) + `}`)
		return false
	})
	b.WriteString(`]}`)
	return b.String()
}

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
func list(limit int, fill func(n int, add func(string))) string { panic("stub") }

func comma(b *strings.Builder, first *bool) { panic("stub") }

func itoa(n int) string  { return strconv.Itoa(n) }
func i64(n int64) string { return strconv.FormatInt(n, 10) }
