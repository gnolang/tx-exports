// Package poll is your Community Poll app.
//
// Anyone can create a poll, vote on it and read the results. The app lives in
// your own namespace, gno.land/r/<your address>/poll, so it's yours.
//
// Quest 2: there's a bug in Vote. Find it, fix it, then deploy.
package ptest1

import (
	"errors"
	"strconv"
	"strings"

	"gno.land/r/g16hx9qj9jrhjekwagl937txl7ensh3rkyc7kjzd/questline"
)

type Poll struct {
	Question string
	Options  []string
	Votes    []int   // one count per option
	Creator  address // whoever created the poll
	Closed   bool
	Voters   map[address]bool // who has voted
}

var polls []*Poll

// CreatePoll starts a new poll and returns its number.
func CreatePoll(cur realm, question string, options []string) (int, error) {
	if strings.TrimSpace(question) == "" {
		return 0, errors.New("a poll needs a question")
	}
	if len(options) < 2 || len(options) > 8 {
		return 0, errors.New("a poll needs between 2 and 8 options")
	}
	opts := make([]string, len(options))
	copy(opts, options)
	polls = append(polls, &Poll{
		Question: question,
		Options:  opts,
		Votes:    make([]int, len(opts)),
		Voters:   map[address]bool{},
		Creator:  cur.Previous().Address(),
	})
	return len(polls) - 1, nil
}

// Vote adds one vote for option in poll pollID.
func Vote(cur realm, pollID int, option int) error {
	p, err := getPoll(pollID)
	if err != nil {
		return err
	}
	if p.Closed {
		return errors.New("this poll is closed")
	}
	if option < 0 || option >= len(p.Options) {
		return errors.New("no such option")
	}
	voter := cur.Previous().Address()
	if p.Voters[voter] {
		return errors.New("you have already voted in this poll")
	}
	p.Voters[voter] = true
	p.Votes[option]++
	return nil
}

// Close stops a poll from taking more votes. Only its creator can close it.
// Notice how it finds out who is calling.
func Close(cur realm, pollID int) error {
	p, err := getPoll(pollID)
	if err != nil {
		return err
	}
	if cur.Previous().Address() != p.Creator {
		return errors.New("only the poll's creator can close it")
	}
	p.Closed = true
	return nil
}

// Tally returns the vote counts for a poll, one number per option.
func Tally(pollID int) ([]int, error) {
	p, err := getPoll(pollID)
	if err != nil {
		return nil, err
	}
	out := make([]int, len(p.Votes))
	copy(out, p.Votes)
	return out, nil
}

func getPoll(pollID int) (*Poll, error) {
	if pollID < 0 || pollID >= len(polls) {
		return nil, errors.New("no poll with number " + strconv.Itoa(pollID))
	}
	return polls[pollID], nil
}

// Register links this app to your Questline progress (Quest 2).
func Register(cur realm) error {
	return questline.Register(cross(cur))
}

// Prove asks Questline to check this app (Quest 3). The verifier calls
// CreatePoll, Vote and Tally for real, as two different voters.
func Prove(cur realm) string {
	return questline.VerifyPoll(cross(cur), CreatePoll, Vote, Tally)
}

func Render(path string) string {
	if len(polls) == 0 {
		return "# My Community Poll\n\nNo polls yet."
	}
	var b strings.Builder
	b.WriteString("# My Community Poll\n\n")
	for i, p := range polls {
		b.WriteString("## " + strconv.Itoa(i) + ". " + escape(p.Question))
		if p.Closed {
			b.WriteString(" (closed)")
		}
		b.WriteString("\n\n")
		for j, opt := range p.Options {
			b.WriteString("- " + escape(opt) + ": " + strconv.Itoa(p.Votes[j]) + "\n")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// escape stops poll text from being read as markdown links or headings.
func escape(s string) string {
	r := strings.NewReplacer("\n", " ", "[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)", "#", "\\#", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}
