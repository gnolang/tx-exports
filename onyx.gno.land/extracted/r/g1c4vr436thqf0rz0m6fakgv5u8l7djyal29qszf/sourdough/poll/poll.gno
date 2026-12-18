// Package poll runs simple polls. Each address votes once, and nobody can vote
// after the closing block, so the results are final once a poll closes.
package poll

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1c4vr436thqf0rz0m6fakgv5u8l7djyal29qszf/sourdough/crumb"
	"gno.land/p/nt/avl/v0"
)

const (
	MaxQuestion = 140 // characters
	MaxOption   = 60  // characters
	MinOptions  = 2
	MaxOptions  = 5
	MinBlocks   = 10      // shortest voting period
	MaxBlocks   = 1000000 // longest voting period
	Cooldown    = 5       // blocks between two polls from one address
)

type poll struct {
	id       int
	author   address
	question string
	options  []string
	counts   []int
	voters   avl.Tree // address -> option index
	created  int64
	closes   int64 // first block where voting is closed
}

var (
	polls      avl.Tree // padded id -> *poll
	lastCreate avl.Tree // address -> height of the latest poll
	nextID     = 1
	self       string // path of this realm, so links keep working in copies
)

func init(cur realm) {
	self = cur.PkgPath()
}

// Create opens a poll and returns its id. Options are separated by "|", for
// example "Rye|Spelt|Wheat". Voting stays open for the given number of blocks.
func Create(cur realm, question, options string, blocks int) int {
	text, err := crumb.Clean(question, MaxQuestion)
	if err != nil {
		panic("question: " + err.Error())
	}
	if len(options) > MaxOptions*(MaxOption*4+1) {
		panic("too many options")
	}
	parts := strings.Split(options, "|")
	if len(parts) < MinOptions || len(parts) > MaxOptions {
		panic("a poll needs " + strconv.Itoa(MinOptions) + " to " + strconv.Itoa(MaxOptions) + " options")
	}
	choices := make([]string, len(parts))
	for i, part := range parts {
		choice, err := crumb.Clean(part, MaxOption)
		if err != nil {
			panic("option " + strconv.Itoa(i+1) + ": " + err.Error())
		}
		for _, earlier := range choices[:i] {
			if strings.EqualFold(earlier, choice) {
				panic("options must be different")
			}
		}
		choices[i] = choice
	}
	if blocks < MinBlocks || blocks > MaxBlocks {
		panic("voting must last " + strconv.Itoa(MinBlocks) + " to " + strconv.Itoa(MaxBlocks) + " blocks")
	}

	author := cur.Previous().Address()
	height := runtime.ChainHeight()
	if last := lastCreate.Get(author.String()); last != nil {
		if wait := last.(int64) + Cooldown - height; wait > 0 {
			panic("please wait " + strconv.FormatInt(wait, 10) + " more blocks before creating another poll")
		}
	}

	id := nextID
	nextID++
	polls.Set(key(id), &poll{
		id:       id,
		author:   author,
		question: text,
		options:  choices,
		counts:   make([]int, len(choices)),
		created:  height,
		closes:   height + int64(blocks),
	})
	lastCreate.Set(author.String(), height)
	chain.Emit("Created", "id", strconv.Itoa(id), "author", author.String())
	return id
}

// Vote records one vote for an option, counted from 0. Each address votes
// once per poll and cannot change its vote.
func Vote(cur realm, id int, option int) {
	p := get(id)
	if runtime.ChainHeight() >= p.closes {
		panic("this poll is closed")
	}
	if option < 0 || option >= len(p.options) {
		panic("no such option")
	}
	voter := cur.Previous().Address()
	if p.voters.Has(voter.String()) {
		panic("this address has already voted")
	}
	p.voters.Set(voter.String(), option)
	p.counts[option]++
	chain.Emit("Voted", "id", strconv.Itoa(id), "voter", voter.String())
}

// Count returns how many polls exist.
func Count() int {
	return polls.Size()
}

// Results returns a copy of the vote counts and whether the poll is closed.
func Results(id int) ([]int, bool) {
	p := get(id)
	counts := make([]int, len(p.counts))
	copy(counts, p.counts)
	return counts, runtime.ChainHeight() >= p.closes
}

// VoteOf returns the option an address chose, or -1 if it has not voted.
func VoteOf(id int, voter address) int {
	if choice := get(id).voters.Get(voter.String()); choice != nil {
		return choice.(int)
	}
	return -1
}

func get(id int) *poll {
	value := polls.Get(key(id))
	if value == nil {
		panic("poll not found")
	}
	return value.(*poll)
}

// key pads the id so that the tree sorts by number.
func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
