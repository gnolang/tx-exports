// Package ballotbox is a small on-chain poll realm for Gno.land.
//
// Anyone can create a poll, the creator adds 2-6 options, and every
// address may cast exactly one vote per poll. The creator can close a
// poll, after which the result is final. All state lives in the realm
// and Render draws a public board that is readable in a browser
// (gnoweb) with no wallet and no frontend.
package ballotbox

import (
	"strconv"
	"strings"
)

// Poll is one question on the board.
type Poll struct {
	ID       uint64
	Creator  address
	Question string
	Options  []string
	Votes    []uint64
	Closed   bool
	voters   map[address]bool
}

const maxOptions = 6
const minOptions = 2
const maxQuestionLen = 140
const maxOptionLen = 60

var polls []*Poll

// ---------------------------------------------------------------------------
// Internal logic (address-explicit, so it can be unit tested with any caller)
// ---------------------------------------------------------------------------

func createPoll(creator address, question string) uint64 {
	question = strings.TrimSpace(question)
	if question == "" {
		panic("question must not be empty")
	}
	if len(question) > maxQuestionLen {
		panic("question is too long")
	}
	p := &Poll{
		ID:       uint64(len(polls)),
		Creator:  creator,
		Question: question,
		voters:   make(map[address]bool),
	}
	polls = append(polls, p)
	return p.ID
}

func getPoll(id uint64) *Poll {
	if id >= uint64(len(polls)) {
		panic("poll does not exist")
	}
	return polls[id]
}

func addOption(caller address, id uint64, text string) {
	p := getPoll(id)
	if caller != p.Creator {
		panic("only the poll creator can add options")
	}
	if p.Closed {
		panic("poll is closed")
	}
	if totalVotes(p) > 0 {
		panic("cannot add options after voting has started")
	}
	text = strings.TrimSpace(text)
	if text == "" {
		panic("option must not be empty")
	}
	if len(text) > maxOptionLen {
		panic("option is too long")
	}
	if len(p.Options) >= maxOptions {
		panic("poll already has the maximum number of options")
	}
	p.Options = append(p.Options, text)
	p.Votes = append(p.Votes, 0)
}

func vote(caller address, id uint64, option uint64) {
	p := getPoll(id)
	if p.Closed {
		panic("poll is closed")
	}
	if len(p.Options) < minOptions {
		panic("poll is not open for voting yet")
	}
	if option >= uint64(len(p.Options)) {
		panic("option does not exist")
	}
	if p.voters[caller] {
		panic("address has already voted on this poll")
	}
	p.voters[caller] = true
	p.Votes[option]++
}

func closePoll(caller address, id uint64) {
	p := getPoll(id)
	if caller != p.Creator {
		panic("only the poll creator can close the poll")
	}
	if p.Closed {
		panic("poll is already closed")
	}
	if len(p.Options) < minOptions {
		panic("poll needs at least two options before it can close")
	}
	p.Closed = true
}

func totalVotes(p *Poll) uint64 {
	var total uint64
	for _, v := range p.Votes {
		total += v
	}
	return total
}

// ---------------------------------------------------------------------------
// Exported realm functions (called on-chain)
// ---------------------------------------------------------------------------

// CreatePoll opens a new, empty poll and returns its id. Add options
// with AddOption before anyone can vote.
func CreatePoll(cur realm, question string) uint64 {
	return createPoll(cur.Previous().Address(), question)
}

// AddOption appends one option to a poll. Creator only, and only
// before the first vote is cast.
func AddOption(cur realm, id uint64, text string) {
	addOption(cur.Previous().Address(), id, text)
}

// Vote casts the caller's single vote for one option of an open poll.
func Vote(cur realm, id uint64, option uint64) {
	vote(cur.Previous().Address(), id, option)
}

// ClosePoll freezes a poll forever. Creator only.
func ClosePoll(cur realm, id uint64) {
	closePoll(cur.Previous().Address(), id)
}

// PollCount returns how many polls exist. Handy for clients.
func PollCount() uint64 {
	return uint64(len(polls))
}

// ---------------------------------------------------------------------------
// Rendering (gnoweb)
// ---------------------------------------------------------------------------

// Render draws the board: "" lists every poll, "poll/<id>" shows one
// poll with its live results.
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 && parts[0] == "poll" {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			return "# BallotBox\n\nUnknown poll.\n"
		}
		if id >= uint64(len(polls)) {
			return "# BallotBox\n\nUnknown poll.\n"
		}
		return renderPoll(polls[id])
	}
	return "# BallotBox\n\nUnknown page. Try the [board](/).\n"
}

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# BallotBox — on-chain polls\n\n")
	b.WriteString("Anyone can open a poll, every address votes once, results are public forever.\n\n")
	if len(polls) == 0 {
		b.WriteString("No polls yet. Create the first one!\n")
		return b.String()
	}
	for _, p := range polls {
		status := "open"
		if p.Closed {
			status = "closed"
		}
		b.WriteString("## [" + p.Question + "](poll/" + strconv.FormatUint(p.ID, 10) + ")\n\n")
		b.WriteString("- status: " + status + "\n")
		b.WriteString("- votes: " + strconv.FormatUint(totalVotes(p), 10) + "\n\n")
	}
	return b.String()
}

func renderPoll(p *Poll) string {
	var b strings.Builder
	b.WriteString("# " + p.Question + "\n\n")
	status := "open"
	if p.Closed {
		status = "closed"
	}
	b.WriteString("Poll #" + strconv.FormatUint(p.ID, 10) + " · " + status +
		" · " + strconv.FormatUint(totalVotes(p), 10) + " votes\n\n")
	if len(p.Options) == 0 {
		b.WriteString("The creator has not added any options yet.\n")
		return b.String()
	}
	// Find the leading option to scale the bars.
	var top uint64
	for _, v := range p.Votes {
		if v > top {
			top = v
		}
	}
	for i, opt := range p.Options {
		v := p.Votes[i]
		bar := ""
		if top > 0 && v > 0 {
			n := int(v * 20 / top)
			if n < 1 {
				n = 1
			}
			bar = " " + strings.Repeat("█", n)
		}
		b.WriteString("- **" + opt + "** — " + strconv.FormatUint(v, 10) + " votes" + bar + "\n")
	}
	return b.String()
}
