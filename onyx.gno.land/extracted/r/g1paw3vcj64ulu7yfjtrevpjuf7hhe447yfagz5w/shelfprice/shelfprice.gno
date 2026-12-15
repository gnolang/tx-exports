// Package shelfprice is a community price-watch board.
//
// Anyone can post a product, the price they saw (in whole currency units),
// and a short note. Other visitors vote a post helpful. The board renders
// as Markdown on gnoweb, most-voted first, so a good deal rises and a stale
// or wrong price sinks. No coins are held or moved by this realm.
package shelfprice

import (
	"strconv"
	"strings"
)

type post struct {
	id     int
	title  string
	price  int
	note   string
	author address
	votes  int
	voters map[address]bool
}

var (
	posts  []*post
	nextID int = 1
)

// AddPost publishes a price observation and returns its id.
// title: 1-60 chars, price: positive whole units, note: up to 140 chars.
func AddPost(cur realm, title string, price int, note string) int {
	title = clean(title)
	note = clean(note)
	if len(title) == 0 || len(title) > 60 {
		panic("title must be 1-60 characters")
	}
	if price <= 0 {
		panic("price must be positive")
	}
	if len(note) > 140 {
		panic("note must be at most 140 characters")
	}
	p := &post{
		id:     nextID,
		title:  title,
		price:  price,
		note:   note,
		author: caller(cur),
		voters: make(map[address]bool),
	}
	nextID++
	posts = append(posts, p)
	return p.id
}

// Vote marks a post helpful. One vote per address; authors cannot vote
// for their own post. Returns the new vote count.
func Vote(cur realm, id int) int {
	p := find(id)
	if p == nil {
		panic("post not found")
	}
	who := caller(cur)
	if who == p.author {
		panic("cannot vote for your own post")
	}
	if p.voters[who] {
		panic("already voted")
	}
	p.voters[who] = true
	p.votes++
	return p.votes
}

// Count returns how many posts are on the board.
func Count() int { return len(posts) }

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("realm not current")
	}
	return cur.Previous().Address()
}

func find(id int) *post {
	for _, p := range posts {
		if p.id == id {
			return p
		}
	}
	return nil
}

// clean strips characters that could break the Markdown rendering.
func clean(s string) string {
	r := strings.NewReplacer(
		"|", " ", "<", " ", ">", " ", "#", " ",
		"[", "(", "]", ")", "`", "'", "\n", " ", "\r", " ",
	)
	return strings.TrimSpace(r.Replace(s))
}

// Render shows the board, most helpful first.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# ShelfPrice — community price-watch board\n\n")
	b.WriteString("Post a price you saw, vote helpful prices up. ")
	b.WriteString("Wrong or stale prices sink. No coins are held here.\n\n")
	if len(posts) == 0 {
		b.WriteString("_No posts yet. Add the first price with `AddPost`._\n")
		return b.String()
	}
	sorted := make([]*post, len(posts))
	copy(sorted, posts)
	for i := 0; i < len(sorted); i++ {
		for j := i + 1; j < len(sorted); j++ {
			if sorted[j].votes > sorted[i].votes ||
				(sorted[j].votes == sorted[i].votes && sorted[j].id < sorted[i].id) {
				sorted[i], sorted[j] = sorted[j], sorted[i]
			}
		}
	}
	b.WriteString("| # | Product | Price | Votes | Note |\n")
	b.WriteString("|---|---------|-------|-------|------|\n")
	for _, p := range sorted {
		b.WriteString("| " + strconv.Itoa(p.id) +
			" | " + p.title +
			" | " + strconv.Itoa(p.price) +
			" | " + strconv.Itoa(p.votes) +
			" | " + p.note + " |\n")
	}
	b.WriteString("\nTotal posts: " + strconv.Itoa(len(posts)) + "\n")
	return b.String()
}
