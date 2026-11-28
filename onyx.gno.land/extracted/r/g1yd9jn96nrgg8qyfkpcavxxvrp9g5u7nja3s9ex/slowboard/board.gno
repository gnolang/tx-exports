// Package slowboard is a deliberately expensive guestbook used to demo
// Assayer. Every cost problem below is intentional and tagged with the
// rule that should catch it. Do NOT copy this code.
package slowboard

import (
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

type Post struct {
	Author address
	Body   string
}

var (
	title = "Slow board"
	posts []Post      // AS-T01: whole slice is re-saved on every append
	likes map[int]int // AS-T01: whole map is re-saved on every write
)

// Post adds a message.
func AddPost(cur realm, body string) int { // AS-T02: body length never checked
	posts = append(posts, Post{Author: cur.Previous().Address(), Body: body})
	return len(posts) - 1
}

// Like adds one like to a post.
func Like(cur realm, id int) {
	if likes == nil {
		likes = map[int]int{}
	}
	likes[id]++
}

// Delete removes a post by shifting the slice.
func Delete(cur realm, id int) {
	if id < 0 || id >= len(posts) {
		panic("no such post")
	}
	if posts[id].Author != cur.Previous().Address() {
		panic("not your post")
	}
	posts = append(posts[:id], posts[id+1:]...) // AS-T03: O(n) delete
}

// SetTitle changes the board title.
func SetTitle(cur realm, t string) { // AS-S06: privileged-looking, no caller check
	title = t
}

// TopAuthor returns the author with the most posts.
func TopAuthor() string {
	best, bestN := "", 0
	for _, p := range posts { // AS-G04: nested loop over state, O(n^2)
		n := 0
		for _, q := range posts {
			if q.Author == p.Author {
				n++
			}
		}
		if n > bestN {
			best, bestN = p.Author.String(), n
		}
	}
	return best
}

// Render lists every post, with no pagination.
func Render(_ string) string {
	out := "# " + title + "\n\n"
	for i, p := range posts { // AS-G02: Render walks all state
		out += ufmt.Sprintf("%d. %s (%d likes)\n", i, p.Body, likes[i]) // AS-G03: string += in loop
	}
	return out + "\n" + strconv.Itoa(len(posts)) + " posts\n"
}
