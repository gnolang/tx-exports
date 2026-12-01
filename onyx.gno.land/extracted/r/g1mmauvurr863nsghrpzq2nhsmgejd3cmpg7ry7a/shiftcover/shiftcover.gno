package shiftcover

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// ShiftCover is a public handover record. It holds no coins or private data.
const (
	maxPosts     = 500
	maxOpenPerID = 3
	pageBase     = "/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover:post/"
)

type post struct {
	id      int
	poster  address
	claimer address
	date    string
	shift   string
	note    string
	expires int64
	status  string
}

var posts []post
var nextID int

func actor(cur realm) address {
	if !cur.IsCurrent() || !cur.Previous().IsUser() {
		panic("user call required")
	}
	return cur.Previous().Address()
}

func PostShift(cur realm, date, shift, note string, expiresUnix int64) int {
	who := actor(cur)
	if len(date) == 0 || len(date) > 20 || len(shift) == 0 || len(shift) > 40 || len(note) > 140 {
		panic("invalid field length")
	}
	if expiresUnix <= time.Now().Unix() || expiresUnix > time.Now().Unix()+60*60*24*30 {
		panic("expiry must be within 30 days")
	}
	open := 0
	for _, p := range posts {
		if p.poster == who && p.status == "Open" && p.expires > time.Now().Unix() {
			open++
		}
	}
	if open >= maxOpenPerID {
		panic("too many open posts")
	}
	next := post{id: nextID + 1, poster: who, date: date, shift: shift, note: note, expires: expiresUnix, status: "Open"}
	if len(posts) < maxPosts {
		posts = append(posts, next)
		nextID++
		return nextID
	}
	// Recycle the oldest closed post or one past its retention window.
	for i, p := range posts {
		if p.status == "Done" || p.status == "Cancelled" || p.expires+60*60*24*30 <= time.Now().Unix() {
			for j := i; j < len(posts)-1; j++ {
				posts[j] = posts[j+1]
			}
			posts[len(posts)-1] = next
			nextID++
			return nextID
		}
	}
	panic("board has 500 retained posts; wait for a slot")
}

func ClaimShift(cur realm, id int) {
	who := actor(cur)
	i := findIndex(id)
	p := posts[i]
	if p.status != "Open" || p.expires <= time.Now().Unix() || p.poster == who {
		panic("post cannot be claimed")
	}
	posts[i].claimer = who
	posts[i].status = "Claimed"
}

func ConfirmHandover(cur realm, id int) {
	who := actor(cur)
	i := findIndex(id)
	p := posts[i]
	if p.poster != who || p.status != "Claimed" {
		panic("only poster can confirm a claim")
	}
	posts[i].status = "Done"
}

func CancelPost(cur realm, id int) {
	who := actor(cur)
	i := findIndex(id)
	p := posts[i]
	if p.poster != who || (p.status != "Open" && p.status != "Claimed") {
		panic("post cannot be cancelled")
	}
	posts[i].status = "Cancelled"
}

func findIndex(id int) int {
	for i, p := range posts {
		if p.id == id {
			return i
		}
	}
	panic("post not found")
}

// GetPost returns values, never a mutable state pointer.
func GetPost(id int) (string, string, string, string, string, int64, string, bool) {
	for _, p := range posts {
		if p.id == id {
			return p.poster.String(), p.claimer.String(), p.date, p.shift, p.note, p.expires, p.status, true
		}
	}
	return "", "", "", "", "", 0, "", false
}

func Render(path string) string {
	out := "# ShiftCover\n\nPublic shift handovers on Gno.land. No coins or private data.\n\n"
	if strings.HasPrefix(path, "post/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "post/"))
		if err != nil || id < 1 {
			return out + "Post not found.\n"
		}
		_, _, _, _, _, _, _, found := GetPost(id)
		if !found {
			return out + "Post not found.\n"
		}
		p := posts[findIndex(id)]
		out += "## Post #" + strconv.Itoa(id) + "\n\n"
		out += "Status: " + p.status + "\n\n"
		out += "Date: " + sanitize.InlineText(p.date) + "\n\n"
		out += "Shift: " + sanitize.InlineText(p.shift) + "\n\n"
		out += "Note: " + sanitize.InlineText(p.note) + "\n\n"
		out += "Poster: " + sanitize.InlineCode(p.poster.String()) + "\n\n"
		if p.status == "Claimed" || p.status == "Done" {
			out += "Claimer: " + sanitize.InlineCode(p.claimer.String()) + "\n\n"
		}
		out += "Claim deadline (Unix): " + strconv.FormatInt(p.expires, 10) + "\n"
		return out
	}
	if path != "" {
		return out + "Page not found.\n"
	}
	out += "## Open shifts\n\n"
	shown := 0
	for i := len(posts) - 1; i >= 0 && shown < 20; i-- {
		p := posts[i]
		if p.status != "Open" || p.expires <= time.Now().Unix() {
			continue
		}
		id := p.id
		out += "- [#" + strconv.Itoa(id) + "](" + pageBase + strconv.Itoa(id) + ") — " + sanitize.InlineText(p.date) + ", " + sanitize.InlineText(p.shift) + "\n"
		shown++
	}
	if shown == 0 {
		out += "No open shifts.\n"
	}
	return out
}
