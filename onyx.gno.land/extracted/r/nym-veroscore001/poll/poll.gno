// Package poll is an example of a realm that gates an action on Vero: people-only
// polls. A wallet votes once, and only if Vero scores it as a person at the poll's bar.
// It holds no coins and moves none.
//
// Two ways to vote show the two ways to use the oracle:
//   - Vote reads the facts already proven on chain: vero.IsHuman(caller, bar).
//   - VoteWithProof carries the wallet's own leaf and proof, and vero.Check verifies
//     them inside the same transaction, storing nothing in the oracle.
package poll

import (
	"chain"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	vero "gno.land/r/nym-veroscore001/oracle"
)

const (
	maxPolls    = 50  // polls this realm keeps; when full it opens no more
	maxByAuthor = 3   // polls one wallet may open, so filling the realm takes 17 people
	maxQuestion = 140 // bytes
	maxOptions  = 5
	maxOption   = 40 // bytes
	openBar     = 50 // person score needed to open a poll, so no script fills the page
	shownPolls  = 20 // newest polls listed on the home page
)

var (
	errNotUser    = errors.New("only a wallet can do this, not another realm")
	errOpenBar    = errors.New("opening a poll needs a Vero person score of 50 or more")
	errFull       = errors.New("this realm keeps at most 50 polls")
	errAuthorFull = errors.New("a wallet can open at most 3 polls")
	errQuestion   = errors.New("question: 1 to 140 letters, digits, spaces or . , ? ! ' -")
	errOptions    = errors.New("options: 2 to 5, split by |, each 1 to 40 letters, digits, spaces or . , ? ! ' -")
	errBar        = errors.New("the bar is a person score from 1 to 100")
	errNoPoll     = errors.New("no such poll")
	errNoOption   = errors.New("no such option")
	errVoted      = errors.New("this wallet already voted in this poll")
	errNotPerson  = errors.New("Vero does not score this wallet as a person at this poll's bar")
	errProofFor   = errors.New("that proof is for another wallet")
	errBadProof   = errors.New("the proof does not check against a current Vero snapshot")
)

type poll struct {
	question string
	options  []string
	votes    []int
	bar      int // person score a voter needs
	author   address
	voters   *avl.Tree // address -> option number
}

var (
	polls  []*poll         // poll n is polls[n-1]
	byWhom = avl.NewTree() // author -> how many polls it opened
)

// Open starts a poll and returns its number. options are 2 to 5 answers split by "|";
// bar is the Vero person score a voter needs, 1 to 100. Opening one takes a person
// score of 50, and a wallet opens at most 3.
func Open(cur realm, question, options string, bar int) int {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic(errNotUser)
	}
	if !vero.IsHuman(caller.Address(), openBar) {
		panic(errOpenBar)
	}
	if len(polls) >= maxPolls {
		panic(errFull)
	}
	mine := 0
	if v := byWhom.Get(caller.Address().String()); v != nil {
		mine = v.(int)
	}
	if mine >= maxByAuthor {
		panic(errAuthorFull)
	}
	if !plainText(question, maxQuestion) {
		panic(errQuestion)
	}
	opts := strings.Split(options, "|")
	if len(opts) < 2 || len(opts) > maxOptions {
		panic(errOptions)
	}
	for i := range opts {
		opts[i] = strings.TrimSpace(opts[i])
		if !plainText(opts[i], maxOption) {
			panic(errOptions)
		}
	}
	if bar < 1 || bar > 100 {
		panic(errBar)
	}
	polls = append(polls, &poll{
		question: question,
		options:  opts,
		votes:    make([]int, len(opts)),
		bar:      bar,
		author:   caller.Address(),
		voters:   avl.NewTree(),
	})
	byWhom.Set(caller.Address().String(), mine+1)
	id := len(polls)
	chain.Emit("PollOpened", "poll", strconv.Itoa(id), "author", caller.Address().String())
	return id
}

// Vote counts the caller's vote for option (1 to the number of options), once per wallet,
// if Vero scores the caller as a person at the poll's bar. Agents never pass.
func Vote(cur realm, id, option int) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic(errNotUser)
	}
	p := pollOf(id)
	if !vero.IsHuman(caller.Address(), p.bar) {
		panic(errNotPerson)
	}
	p.count(id, caller.Address(), option)
}

// VoteWithProof is Vote for a wallet whose facts are not on chain yet: it carries its own
// leaf, index and proof from the latest Vero snapshot, checked here and not stored.
func VoteWithProof(cur realm, id, option int, leaf string, index int, aunts string) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic(errNotUser)
	}
	p := pollOf(id)
	wallet, person, _, ok := vero.Check(leaf, index, aunts)
	switch {
	case !ok:
		panic(errBadProof)
	case wallet != caller.Address():
		panic(errProofFor)
	case person < p.bar: // an agent's person score is 0
		panic(errNotPerson)
	}
	p.count(id, caller.Address(), option)
}

func (p *poll) count(id int, voter address, option int) {
	if option < 1 || option > len(p.options) {
		panic(errNoOption)
	}
	if p.voters.Has(voter.String()) {
		panic(errVoted)
	}
	p.voters.Set(voter.String(), option)
	p.votes[option-1]++
	chain.Emit("Voted", "poll", strconv.Itoa(id), "voter", voter.String(), "option", strconv.Itoa(option))
}

// Results reads one poll: its question, options, votes for each and the bar.
func Results(id int) (question string, options []string, votes []int, bar int) {
	p := pollOf(id)
	return p.question, append([]string{}, p.options...), append([]int{}, p.votes...), p.bar
}

// VoteOf is the option a wallet voted for in a poll, or 0.
func VoteOf(id int, voter address) int {
	v := pollOf(id).voters.Get(voter.String())
	if v == nil {
		return 0
	}
	return v.(int)
}

// Count is how many polls were opened.
func Count() int { return len(polls) }

func pollOf(id int) *poll {
	if id < 1 || id > len(polls) {
		panic(errNoPoll)
	}
	return polls[id-1]
}

// plainText keeps poll text to characters that cannot break a page.
func plainText(s string, limit int) bool {
	if len(s) == 0 || len(s) > limit || strings.TrimSpace(s) != s {
		return false
	}
	for _, r := range s {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9':
		case r == ' ' || r == '.' || r == ',' || r == '?' || r == '!' || r == '\'' || r == '-':
		default:
			return false
		}
	}
	return true
}
