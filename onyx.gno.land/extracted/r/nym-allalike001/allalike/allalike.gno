// Package allalike is a shelf of text adventures and the one tree of
// everything anybody has done in them.
//
// A story is a file for the Z-machine, the virtual machine behind Zork. Its
// first prompt is the root of a tree. Playing some moves from any position
// adds a position below it, and since the machine is deterministic, the same
// moves always lead to the same place: nobody can claim a score, they can
// only play it.
//
// Reading costs nothing, and neither does playing in the pages Render
// returns. Only keeping a position takes a transaction.
package allalike

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/nym-allalike001/zm"
	"gno.land/p/nt/bptree/v0"
)

const (
	seed     = 1    // of every story's random numbers: dfrotz -s 1 plays the same game
	maxTurns = 200  // in one call; gas runs out first in most stories
	maxMove  = 120  // letters in one command
	maxNote  = 80   // letters in one note
	maxSaid  = 1500 // letters kept of a story's last words
	maxWall  = 100  // notes in one room
	maxOwn   = 3    // notes by one player in one room
	maxSeen  = 100  // positions below one that Play compares moves with
)

// Story is a published story file.
type Story struct {
	ID      int
	Title   string
	Author  string
	Licence string
	Blurb   string
	Max     int // the score that counts as finishing, 0 if it keeps none
	By      address
	Height  int64
	Sum     string // SHA-256 of the file

	data      []byte
	root      *Position
	best      *Position // highest score, fewest turns, first to get there
	positions int
	found     int // rooms on the map
	finished  int // times somebody reached Max
}

// Position is a point in a story that somebody played to and kept.
type Position struct {
	ID     int
	Story  *Story
	Parent *Position
	Moves  string // the commands since Parent, joined by ";"
	Turns  int    // commands since the beginning
	By     address
	Name   string // how the player signed it, may be empty
	Height int64
	Score  int
	Room   int    // object number of the location, 0 if unknown
	Said   string // the end of what the story printed last
	Over   bool   // the story has ended here

	save  string
	child *Position // the latest position below this one
	older *Position // the one added to Parent before this
}

// Room is a location somebody has been to.
type Room struct {
	Object int
	Name   string
	By     address // who got here first
	Signed string
	Height int64
	Exits  string // "n:88 e:12": directions walked and the rooms behind them
	notes  []*Note
}

// Note is a few words left in a room for whoever comes next.
type Note struct {
	ID     int
	Room   *Room
	At     int // the position it was written from
	By     address
	Signed string
	Height int64
	Text   string
}

// The indexes are B+ trees: a key costs about 400 bytes of storage deposit in
// one and 2,000 in an AVL tree. docs/gas.md has the measurements.
//
// Every list a page shows comes from a range of one of them, so no page or
// call has to look at more than it shows, however large the tree grows.
var (
	stories   []*Story
	sums      = bptree.NewBPTree32() // sha256 + publisher -> story ID
	positions = bptree.NewBPTree32() // key(ID) -> *Position
	byStory   = bptree.NewBPTree32() // key(story) + key(ID) -> *Position
	byPlayer  = bptree.NewBPTree32() // address + key(ID) -> *Position
	rooms     = bptree.NewBPTree32() // key(story) + key(object) -> *Room
	notes     = bptree.NewBPTree32() // key(ID) -> *Note
	lastPos   int
	lastNote  int
)

// Publish puts a story file on the shelf for good and returns its number.
// Anyone can publish; say who wrote the story and under what licence. The
// file must be version 3, 4, 5, 7 or 8 and reach its first prompt. One
// publisher can put a file up once; somebody else may put up the same file
// with their own title and notes.
func Publish(cur realm, title, author, licence, blurb string, max int, file []byte) int {
	title, author = clean(title, 60), clean(author, 60)
	licence, blurb = clean(licence, 60), clean(blurb, 300)
	if title == "" || author == "" || licence == "" {
		panic("a story needs a title, an author and a licence")
	}
	if max < 0 || max > 32767 {
		panic("the maximum score must be between 0 and 32767")
	}
	digest := sha256.Sum256(file)
	sum := hex.EncodeToString(digest[:])
	by := cur.Previous().Address()
	if v := sums.Get(sum + by.String()); v != nil {
		panic("you published this file as story " + strconv.Itoa(v.(int)))
	}
	s := &Story{
		ID: len(stories) + 1, Title: title, Author: author, Licence: licence, Blurb: blurb, Max: max,
		By: by, Height: runtime.ChainHeight(), Sum: sum,
		data: append([]byte(nil), file...),
	}
	m, err := zm.New(s.data, seed)
	if err != nil {
		panic(err.Error())
	}
	m.Run(zm.Turn)
	if !waiting(m) {
		panic("the story never reaches a prompt: " + m.Err())
	}
	stories = append(stories, s)
	sums.Set(sum+by.String(), s.ID)
	t := observe(m, s, "")
	s.root = keep(s, nil, "", 0, t, m, s.By, "")
	s.best = s.root
	s.visit(nil, t, s.By, "")
	chain.Emit("Publish", "story", strconv.Itoa(s.ID), "title", title, "sha256", sum)
	return s.ID
}

// Play carries on from position from with moves, commands separated by ";",
// and keeps where that leads. It returns the number of the new position. An
// empty command is written "_". name signs the position and may be empty.
//
// If somebody already made exactly these moves from there, nothing is stored
// and Play returns their position.
func Play(cur realm, from int, moves, name string) int {
	p := position(from)
	list := split(moves)
	if len(list) == 0 {
		panic("no moves")
	}
	name = signature(name)
	joined := strings.Join(list, ";")
	n := 0
	for q := p.child; q != nil && n < maxSeen; q = q.older {
		if q.Moves == joined {
			return q.ID
		}
		n++
	}
	m, turns := play(p, list)
	if m.Status() == zm.Failed {
		panic("the story broke at move " + strconv.Itoa(len(turns)) + ": " + m.Err())
	}
	if len(turns) < len(list) {
		panic("the story ends after move " + strconv.Itoa(len(turns)))
	}
	s, by := p.Story, cur.Previous().Address()
	here := p.Room
	for _, t := range turns {
		s.visit(&here, t, by, name)
	}
	q := keep(s, p, joined, p.Turns+len(list), turns[len(turns)-1], m, by, name)
	if s.Max > 0 && (q.Score > s.best.Score || q.Score == s.best.Score && q.Turns < s.best.Turns) {
		s.best = q
	}
	if s.Max > 0 && q.Score >= s.Max && p.Score < s.Max {
		s.finished++
	}
	chain.Emit("Play", "story", strconv.Itoa(s.ID), "from", strconv.Itoa(from), "position", strconv.Itoa(q.ID), "score", strconv.Itoa(q.Score))
	return q.ID
}

// Leave writes a note in the room of position at, which must be one of the
// caller's own: you can only write where you have been. The story's parser
// decides what can be said, because every word must be in its dictionary.
// That leaves plenty of room for advice and none for links.
func Leave(cur realm, at int, text string) int {
	p := position(at)
	by := cur.Previous().Address()
	if p.By != by {
		panic("position " + strconv.Itoa(at) + " is not yours")
	}
	r := p.Story.room(p.Room)
	if r == nil {
		panic("there is no room to write in")
	}
	text = strings.Join(strings.Fields(strings.ToLower(text)), " ")
	if text == "" || len(text) > maxNote {
		panic("a note is 1 to " + strconv.Itoa(maxNote) + " letters")
	}
	if w := unknown(p.Story, text); w != "" {
		panic("the story does not know the word " + strconv.Quote(w))
	}
	if len(r.notes) >= maxWall {
		panic("this wall is full")
	}
	own := 0
	for _, x := range r.notes {
		if x.By == by {
			own++
		}
	}
	if own >= maxOwn {
		panic("you have left " + strconv.Itoa(maxOwn) + " notes here already")
	}
	lastNote++
	n := &Note{ID: lastNote, Room: r, At: at, By: by, Signed: p.Name, Height: runtime.ChainHeight(), Text: text}
	r.notes = append(r.notes, n)
	notes.Set(key(n.ID), n)
	chain.Emit("Leave", "story", strconv.Itoa(p.Story.ID), "room", r.Name, "note", strconv.Itoa(n.ID))
	return n.ID
}

// Erase removes one of the caller's notes and frees its storage deposit.
func Erase(cur realm, id int) {
	v := notes.Get(key(id))
	if v == nil {
		panic("no note " + strconv.Itoa(id))
	}
	n := v.(*Note)
	if n.By != cur.Previous().Address() {
		panic("note " + strconv.Itoa(id) + " is not yours")
	}
	r := n.Room
	for i, x := range r.notes {
		if x == n {
			r.notes = append(r.notes[:i], r.notes[i+1:]...)
			break
		}
	}
	notes.Remove(key(id))
}

// Forget removes one of the caller's positions and frees its storage deposit.
// Only the end of a branch can go, and not a story's best line: once
// somebody carries on from a position, it stays. Rooms found on the way stay
// on the map.
func Forget(cur realm, id int) {
	p := position(id)
	if p.By != cur.Previous().Address() {
		panic("position " + strconv.Itoa(id) + " is not yours")
	}
	if p.Parent == nil || p == p.Story.best || p.child != nil {
		panic("others depend on position " + strconv.Itoa(id))
	}
	if p.Parent.child == p {
		p.Parent.child = p.older
	} else {
		q := p.Parent.child
		for q.older != p {
			q = q.older
		}
		q.older = p.older
	}
	p.Story.positions--
	positions.Remove(key(id))
	byStory.Remove(key(p.Story.ID) + key(id))
	byPlayer.Remove(p.By.String() + key(id))
}

// keep stores the position m is in.
func keep(s *Story, from *Position, moves string, turns int, t turn, m *zm.Machine, by address, name string) *Position {
	lastPos++
	said := t.said
	if len(said) > maxSaid {
		said = said[len(said)-maxSaid:]
		for len(said) > 0 && said[0]&0xc0 == 0x80 { // start on a whole character
			said = said[1:]
		}
	}
	p := &Position{
		ID: lastPos, Story: s, Parent: from, Moves: moves, Turns: turns,
		By: by, Name: name, Height: runtime.ChainHeight(),
		Score: t.score, Room: t.room, Said: said, Over: !waiting(m),
		save: m.Save(),
	}
	if from != nil {
		p.older = from.child
		from.child = p
	}
	s.positions++
	positions.Set(key(p.ID), p)
	byStory.Set(key(s.ID)+key(p.ID), p)
	byPlayer.Set(by.String()+key(p.ID), p)
	return p
}

func story(id int) *Story {
	if id < 1 || id > len(stories) {
		panic("no story " + strconv.Itoa(id))
	}
	return stories[id-1]
}

func position(id int) *Position {
	v := positions.Get(key(id))
	if v == nil {
		panic("no position " + strconv.Itoa(id))
	}
	return v.(*Position)
}

// key pads a number so that a tree sorts it as one.
func key(id int) string {
	s := strconv.Itoa(id)
	if len(s) < 8 {
		s = "00000000"[len(s):] + s
	}
	return s
}
