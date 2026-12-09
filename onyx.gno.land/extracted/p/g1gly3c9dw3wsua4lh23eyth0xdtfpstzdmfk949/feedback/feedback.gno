// Package feedback collects ratings and poll votes with one voice per voter.
//
// It does not decide who may speak: the realm that stores the values checks
// that before calling Rate or Vote. Doorlist, for example, lets only guests
// whose ticket was checked in with a door code take part, so the results
// come from people who were in the room.
//
//	var r feedback.Ratings
//	r.Rate("session-3", voter, 5)       // 1 to 5 stars; rating again replaces
//	avg10, n := r.Average("session-3")  // 47, 12 means 4.7 stars from 12 people
//
//	var polls feedback.Polls
//	p, _ := polls.Create("Next topic?", []string{"Realms", "Packages"}, closes)
//	polls.Vote(p.ID, voter, 1, now)     // one vote per voter, final
package feedback

import (
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	MaxPolls    = 50
	MaxOptions  = 10
	MaxQuestion = 140
	MaxOption   = 60
)

var (
	ErrStars    = errors.New("feedback: rate 1 to 5")
	ErrFull     = errors.New("feedback: too many polls")
	ErrQuestion = errors.New("feedback: a poll needs a question and 2 to 10 options")
	ErrNoPoll   = errors.New("feedback: no such poll")
	ErrClosed   = errors.New("feedback: the poll is closed")
	ErrOption   = errors.New("feedback: no such option")
	ErrVoted    = errors.New("feedback: you have already voted")
)

// Ratings keeps 1-5 star ratings per subject, one per voter.
type Ratings struct {
	votes  avl.Tree // subject + "/" + voter -> int stars
	sums   avl.Tree // subject -> *tally
	voters avl.Tree // voter -> int, subjects rated (for "did they rate")
}

type tally struct {
	sum, count int
}

// Rate records voter's stars for subject, replacing an earlier rating.
func (r *Ratings) Rate(subject string, voter address, stars int) error {
	if stars < 1 || stars > 5 {
		return ErrStars
	}
	k := subject + "/" + voter.String()
	t := r.tally(subject)
	if old := r.votes.Get(k); old != nil {
		t.sum -= old.(int)
	} else {
		t.count++
		n := 0
		if v := r.voters.Get(voter.String()); v != nil {
			n = v.(int)
		}
		r.voters.Set(voter.String(), n+1)
	}
	t.sum += stars
	r.votes.Set(k, stars)
	return nil
}

// Rating returns voter's stars for subject, 0 if they have not rated it.
func (r *Ratings) Rating(subject string, voter address) int {
	if v := r.votes.Get(subject + "/" + voter.String()); v != nil {
		return v.(int)
	}
	return 0
}

// Average returns the mean rating times ten (47 = 4.7) and the number of
// ratings.
func (r *Ratings) Average(subject string) (tenths, count int) {
	v := r.sums.Get(subject)
	if v == nil {
		return 0, 0
	}
	t := v.(*tally)
	if t.count == 0 {
		return 0, 0
	}
	return (t.sum*10 + t.count/2) / t.count, t.count
}

// Stars formats an average as "4.7 ★ (12)" or "no ratings yet".
func (r *Ratings) Stars(subject string) string {
	avg, n := r.Average(subject)
	if n == 0 {
		return "no ratings yet"
	}
	return strconv.Itoa(avg/10) + "." + strconv.Itoa(avg%10) + " ★ (" + strconv.Itoa(n) + ")"
}

func (r *Ratings) tally(subject string) *tally {
	if v := r.sums.Get(subject); v != nil {
		return v.(*tally)
	}
	t := &tally{}
	r.sums.Set(subject, t)
	return t
}

// Poll is a question with fixed options; each voter votes once.
type Poll struct {
	ID       int
	Question string
	Options  []string
	Counts   []int
	Closes   time.Time
	votes    avl.Tree // voter -> int option index
}

// Polls is a list of polls. The zero value is ready to use.
type Polls struct {
	list []*Poll
}

// Create adds a poll that takes votes until closes.
func (ps *Polls) Create(question string, options []string, closes time.Time) (Poll, error) {
	if len(ps.list) >= MaxPolls {
		return Poll{}, ErrFull
	}
	question = clean(question, MaxQuestion)
	var opts []string
	for _, o := range options {
		if o = clean(o, MaxOption); o != "" {
			opts = append(opts, o)
		}
	}
	if question == "" || len(opts) < 2 || len(opts) > MaxOptions {
		return Poll{}, ErrQuestion
	}
	p := &Poll{ID: len(ps.list) + 1, Question: question, Options: opts, Counts: make([]int, len(opts)), Closes: closes}
	ps.list = append(ps.list, p)
	return p.copy(), nil
}

// Vote records voter's choice (1-based option) in poll id. A vote is final.
func (ps *Polls) Vote(id int, voter address, option int, now time.Time) error {
	p := ps.poll(id)
	if p == nil {
		return ErrNoPoll
	}
	if !now.Before(p.Closes) {
		return ErrClosed
	}
	if option < 1 || option > len(p.Options) {
		return ErrOption
	}
	if p.votes.Has(voter.String()) {
		return ErrVoted
	}
	p.votes.Set(voter.String(), option)
	p.Counts[option-1]++
	return nil
}

// Voted returns the option voter chose in poll id, 0 if none.
func (ps *Polls) Voted(id int, voter address) int {
	p := ps.poll(id)
	if p == nil {
		return 0
	}
	if v := p.votes.Get(voter.String()); v != nil {
		return v.(int)
	}
	return 0
}

// Get returns a copy of poll id.
func (ps *Polls) Get(id int) (Poll, bool) {
	if p := ps.poll(id); p != nil {
		return p.copy(), true
	}
	return Poll{}, false
}

// All returns copies of every poll, oldest first.
func (ps *Polls) All() []Poll {
	out := make([]Poll, len(ps.list))
	for i, p := range ps.list {
		out[i] = p.copy()
	}
	return out
}

// Markdown renders a poll's results as a table with bars. voteLink, when
// not nil, makes each option a link (for example a transaction link).
func (p Poll) Markdown(now time.Time, voteLink func(option int) string) string {
	total := 0
	for _, c := range p.Counts {
		total += c
	}
	var b strings.Builder
	b.WriteString("**" + sanitize.InlineText(p.Question) + "**")
	if now.Before(p.Closes) {
		b.WriteString(" · open until " + p.Closes.UTC().Format("2 Jan 15:04 UTC"))
	} else {
		b.WriteString(" · closed")
	}
	b.WriteString("\n\n| Option | Votes | |\n|---|---|---|\n")
	for i, o := range p.Options {
		label := sanitize.TableCell(o)
		if voteLink != nil && now.Before(p.Closes) {
			label = "[" + label + "](" + voteLink(i+1) + ")"
		}
		bar := ""
		if total > 0 {
			bar = strings.Repeat("█", p.Counts[i]*20/total)
		}
		b.WriteString("| " + label + " | " + strconv.Itoa(p.Counts[i]) + " | " + bar + " |\n")
	}
	return b.String()
}

func (p *Poll) copy() Poll {
	c := Poll{ID: p.ID, Question: p.Question, Closes: p.Closes}
	c.Options = append([]string(nil), p.Options...)
	c.Counts = append([]int(nil), p.Counts...)
	return c
}

func (ps *Polls) poll(id int) *Poll {
	if id < 1 || id > len(ps.list) {
		return nil
	}
	return ps.list[id-1]
}

func clean(s string, max int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) <= max {
		return s
	}
	cut := 0
	for i := range s {
		if i > max {
			break
		}
		cut = i
	}
	return s[:cut]
}
