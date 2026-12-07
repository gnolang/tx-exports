// Package tavernboard implements Tavern Board, a community guestbook
// realm for Gno.land with a built-in reputation system.
//
// Anyone can sign the board with a short message. Other visitors can
// "cheer" a message they like. Signing earns the author reputation
// points, and every cheer an entry receives earns its author more.
// The board renders as Markdown, so it reads natively in any Gno.land
// explorer: newest signatures first, plus a leaderboard of the most
// appreciated regulars.
package tavernboard

import (
	"strconv"
	"strings"
)

// Scoring rules.
const (
	maxTextLen  = 280 // characters per signature
	signPoints  = 1   // points for signing the board
	cheerPoints = 2   // points to the author per cheer received
	maxRendered = 20  // entries shown on the front page
)

// Entry is one signature on the board.
type Entry struct {
	ID     int
	Author address
	Text   string
	Cheers int
}

var (
	entries []*Entry
	rep     = map[address]int{}
	cheered = map[string]bool{} // "<entryID>:<cheerer>" -> already cheered
	nextID  = 1
)

// Sign posts a new guestbook entry from the caller and returns its ID.
// The author earns signPoints reputation.
func Sign(cur realm, text string) int {
	author := cur.Previous().Address()
	text = strings.TrimSpace(text)
	if text == "" {
		panic("tavernboard: message cannot be empty")
	}
	if len(text) > maxTextLen {
		panic("tavernboard: message too long (max 280 characters)")
	}
	e := &Entry{ID: nextID, Author: author, Text: text}
	entries = append(entries, e)
	nextID++
	rep[author] += signPoints
	return e.ID
}

// Cheer gives one cheer to another visitor's entry and returns the
// entry's new cheer count. The entry's author earns cheerPoints
// reputation. A visitor cannot cheer their own entry, nor the same
// entry twice.
func Cheer(cur realm, id int) int {
	caller := cur.Previous().Address()
	e := findEntry(id)
	if e == nil {
		panic("tavernboard: entry not found")
	}
	if e.Author == caller {
		panic("tavernboard: you cannot cheer your own entry")
	}
	key := strconv.Itoa(id) + ":" + string(caller)
	if cheered[key] {
		panic("tavernboard: you already cheered this entry")
	}
	cheered[key] = true
	e.Cheers++
	rep[e.Author] += cheerPoints
	return e.Cheers
}

// EntryCount returns how many entries the board holds.
func EntryCount() int {
	return len(entries)
}

// Reputation returns the reputation points of an address.
func Reputation(addr address) int {
	return rep[addr]
}

// CheersOf returns the cheer count of an entry, or -1 if there is no
// such entry.
func CheersOf(id int) int {
	e := findEntry(id)
	if e == nil {
		return -1
	}
	return e.Cheers
}

// EntryText returns the text of an entry, or "" if there is no such
// entry.
func EntryText(id int) string {
	e := findEntry(id)
	if e == nil {
		return ""
	}
	return e.Text
}

func findEntry(id int) *Entry {
	for _, e := range entries {
		if e.ID == id {
			return e
		}
	}
	return nil
}

// Render draws the board as Markdown.
//
// Paths:
//   - ""        front page: latest entries + leaderboard
//   - "e/<id>"  a single entry
//   - "about"   what this board is
func Render(path string) string {
	switch {
	case path == "about":
		return "# About Tavern Board\n\n" +
			"A community guestbook on Gno.land. Sign the board, cheer " +
			"the signatures you like, and climb the regulars' leaderboard.\n\n" +
			"- Signing earns **1** reputation point.\n" +
			"- Every cheer your signature receives earns **2** more.\n" +
			"- One cheer per visitor per signature — no cheering yourself.\n"
	case strings.HasPrefix(path, "e/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "e/"))
		if err != nil {
			return "Invalid entry path."
		}
		e := findEntry(id)
		if e == nil {
			return "No such entry."
		}
		return "# Entry #" + strconv.Itoa(e.ID) + "\n\n" +
			"> " + e.Text + "\n\n" +
			"— " + string(e.Author) + " · 🍻 " + strconv.Itoa(e.Cheers) + " cheers\n"
	default:
		var b strings.Builder
		b.WriteString("# 🍻 Tavern Board\n\n")
		b.WriteString("A community guestbook on Gno.land. ")
		b.WriteString("Sign the board, cheer what you like, become a regular.\n\n")
		b.WriteString("## Latest signatures\n\n")
		if len(entries) == 0 {
			b.WriteString("_The board is empty — be the first to sign it!_\n")
		}
		shown := 0
		for i := len(entries) - 1; i >= 0 && shown < maxRendered; i-- {
			e := entries[i]
			b.WriteString("- **#" + strconv.Itoa(e.ID) + "** " + e.Text + "\n")
			b.WriteString("  — " + string(e.Author) + " · 🍻 " + strconv.Itoa(e.Cheers) + "\n")
			shown++
		}
		b.WriteString("\n## Regulars' leaderboard\n\n")
		top := leaderboard(10)
		if len(top) == 0 {
			b.WriteString("_No regulars yet._\n")
		}
		for i, s := range top {
			b.WriteString(strconv.Itoa(i+1) + ". " + string(s.addr) +
				" — **" + strconv.Itoa(s.points) + "** pts\n")
		}
		return b.String()
	}
}

type score struct {
	addr   address
	points int
}

// leaderboard returns up to n addresses sorted by reputation, highest
// first (ties broken by address for determinism).
func leaderboard(n int) []score {
	var all []score
	for a, p := range rep {
		all = append(all, score{addr: a, points: p})
	}
	// Small board: a simple insertion sort is plenty.
	for i := 1; i < len(all); i++ {
		for j := i; j > 0; j-- {
			if all[j].points > all[j-1].points ||
				(all[j].points == all[j-1].points && string(all[j].addr) < string(all[j-1].addr)) {
				all[j], all[j-1] = all[j-1], all[j]
			} else {
				break
			}
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}
