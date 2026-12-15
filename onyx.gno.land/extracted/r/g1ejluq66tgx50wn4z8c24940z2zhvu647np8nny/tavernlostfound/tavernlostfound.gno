// Package tavernlostfound is a small on-chain lost-and-found board for
// Gno.land, built for the Gnome Tavern Hackathon (DoraHacks).
//
// Anyone can post a lost or found item; anyone can claim an open item
// (for example the owner recognising their property). No coins are held,
// moved, or escrowed by this realm: it is a public notice board whose
// state lives entirely on-chain and whose Render output is readable in a
// browser via gnoweb with no wallet and no frontend.
package tavernlostfound

import (
	"strconv"
	"strings"
)

// Item is one lost-or-found notice.
type Item struct {
	ID       int
	Title    string
	Desc     string
	Poster   string
	Claimed  bool
	Claimant string
}

var (
	items  []Item
	nextID = 1
)

const (
	maxTitleLen  = 80
	maxDescLen   = 280
	maxNameLen   = 40
)

// Post adds a new open notice and returns its id.
// title, desc and poster must be non-empty and within the length caps.
func Post(cur realm, title string, desc string, poster string) int {
	title = strings.TrimSpace(title)
	desc = strings.TrimSpace(desc)
	poster = strings.TrimSpace(poster)
	if title == "" || len(title) > maxTitleLen {
		panic("title must be 1-80 characters")
	}
	if desc == "" || len(desc) > maxDescLen {
		panic("description must be 1-280 characters")
	}
	if poster == "" || len(poster) > maxNameLen {
		panic("poster must be 1-40 characters")
	}
	id := nextID
	nextID++
	items = append(items, Item{
		ID:     id,
		Title:  title,
		Desc:   desc,
		Poster: poster,
	})
	return id
}

// Claim marks an open item as claimed by claimant.
// It panics if the item does not exist or was already claimed.
func Claim(cur realm, id int, claimant string) {
	claimant = strings.TrimSpace(claimant)
	if claimant == "" || len(claimant) > maxNameLen {
		panic("claimant must be 1-40 characters")
	}
	for i := range items {
		if items[i].ID == id {
			if items[i].Claimed {
				panic("item already claimed")
			}
			items[i].Claimed = true
			items[i].Claimant = claimant
			return
		}
	}
	panic("item not found")
}

// Count returns the total number of notices ever posted.
func Count() int {
	return len(items)
}

// OpenCount returns the number of notices not yet claimed.
func OpenCount() int {
	n := 0
	for _, it := range items {
		if !it.Claimed {
			n++
		}
	}
	return n
}

// sanitize keeps user text from breaking the Markdown table in Render.
func sanitize(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

// Render draws the board as Markdown for gnoweb.
// An empty path lists every notice; a numeric path shows one notice.
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err == nil {
			for _, it := range items {
				if it.ID == id {
					status := "open"
					if it.Claimed {
						status = "claimed by " + sanitize(it.Claimant)
					}
					return "# Item " + strconv.Itoa(it.ID) + ": " + sanitize(it.Title) +
						"\n\n" + sanitize(it.Desc) +
						"\n\n- Posted by: " + sanitize(it.Poster) +
						"\n- Status: " + status + "\n"
				}
			}
		}
		return "# Not found\n\nNo item with that id.\n"
	}

	out := "# Tavern Lost & Found\n\n"
	out += "A public on-chain notice board. Post a lost or found item, " +
		"claim it when it is reunited with its owner.\n\n"
	out += "Total notices: " + strconv.Itoa(Count()) +
		" | Open: " + strconv.Itoa(OpenCount()) + "\n\n"
	if len(items) == 0 {
		return out + "_No notices yet. Be the first to post one._\n"
	}
	out += "| ID | Title | Posted by | Status |\n"
	out += "|---|---|---|---|\n"
	for _, it := range items {
		status := "open"
		if it.Claimed {
			status = "claimed by " + sanitize(it.Claimant)
		}
		out += "| " + strconv.Itoa(it.ID) +
			" | " + sanitize(it.Title) +
			" | " + sanitize(it.Poster) +
			" | " + status + " |\n"
	}
	return out
}
