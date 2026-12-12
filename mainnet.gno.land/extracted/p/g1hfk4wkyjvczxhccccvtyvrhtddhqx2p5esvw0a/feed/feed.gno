// Package feed lets a realm publish exact items (id, title, body) beside its
// page, so a watcher such as Belfry can report "item 12 was added" instead of
// diffing rendered lines.
//
// It is optional: Belfry watches any page without it. A realm that wants
// precise pings keeps a *Feed and exports one read-only function:
//
//	var posts = feed.New()
//
//	func FeedSince(after int) string { return posts.Encode(after, 50) }
//
// Encode returns one line per item with an id greater than after, oldest
// first: the id, the block height it was added at, the title and the body,
// separated by tabs. Title and body are Go-quoted, so neither can contain a
// raw tab or newline.
package feed

import (
	"chain/runtime"
	"strconv"
	"strings"
)

const (
	MaxTitle = 80
	MaxBody  = 280
)

// Item is one published entry. IDs start at 1 and never repeat.
type Item struct {
	ID     int
	Height int64
	Title  string
	Body   string
}

// Feed is an append-only list of items. The realm that holds it decides who
// may add to it.
type Feed struct {
	items []Item
}

func New() *Feed { return &Feed{} }

// Add validates and appends an item at the current block height.
func (f *Feed) Add(title, body string) Item {
	title = strings.TrimSpace(title)
	body = strings.TrimSpace(body)
	if title == "" {
		panic("feed: title is empty")
	}
	if len(title) > MaxTitle {
		panic("feed: title is longer than " + strconv.Itoa(MaxTitle) + " bytes")
	}
	if len(body) > MaxBody {
		panic("feed: body is longer than " + strconv.Itoa(MaxBody) + " bytes")
	}
	it := Item{ID: len(f.items) + 1, Height: runtime.ChainHeight(), Title: title, Body: body}
	f.items = append(f.items, it)
	return it
}

func (f *Feed) Len() int { return len(f.items) }

// Since returns up to limit items with an id greater than after, oldest first.
func (f *Feed) Since(after, limit int) []Item {
	if after < 0 {
		after = 0
	}
	if limit <= 0 || after >= len(f.items) {
		return nil
	}
	end := after + limit
	if end > len(f.items) {
		end = len(f.items)
	}
	out := make([]Item, end-after)
	copy(out, f.items[after:end])
	return out
}

// Encode is the machine form a watcher reads (see the package comment).
func (f *Feed) Encode(after, limit int) string {
	var b strings.Builder
	for _, it := range f.Since(after, limit) {
		b.WriteString(strconv.Itoa(it.ID))
		b.WriteString("\t")
		b.WriteString(strconv.FormatInt(it.Height, 10))
		b.WriteString("\t")
		b.WriteString(strconv.Quote(it.Title))
		b.WriteString("\t")
		b.WriteString(strconv.Quote(it.Body))
		b.WriteString("\n")
	}
	return b.String()
}

// Render lists the newest items first as markdown, up to limit.
func (f *Feed) Render(limit int) string {
	if len(f.items) == 0 {
		return "_Nothing published yet._\n"
	}
	var b strings.Builder
	n := 0
	for i := len(f.items) - 1; i >= 0 && n < limit; i-- {
		it := f.items[i]
		b.WriteString("- **#" + strconv.Itoa(it.ID) + " " + it.Title + "**")
		if it.Body != "" {
			b.WriteString(": " + it.Body)
		}
		b.WriteString("\n")
		n++
	}
	return b.String()
}
