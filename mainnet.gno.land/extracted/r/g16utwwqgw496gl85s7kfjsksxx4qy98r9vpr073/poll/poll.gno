// Package poll is a small on-chain poll board: anyone can open a poll with
// two to six options, every address votes once per poll, and the creator
// can close it. Results are public and rendered as Markdown.
package poll

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	maxQuestionLen = 140
	maxOptionLen   = 64
	minOptions     = 2
	maxOptions     = 6
	renderLimit    = 20
	barWidth       = 20
)

// Poll is one question and its tally.
type Poll struct {
	ID       int
	Creator  address
	Question string
	Options  []string
	Votes    []int
	Closed   bool
	Height   int64
	voters   *avl.Tree // address -> option index (0-based)
}

// polls maps a zero-padded id to *Poll, so iteration follows creation order.
var polls = avl.NewTree()

// CreatePoll opens a poll. options is a list separated by "|", for example
// "Gno|Go|Both". It returns the new poll's id.
func CreatePoll(cur realm, question, options string) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()

	question = strings.TrimSpace(question)
	if question == "" {
		panic("question cannot be empty")
	}
	if len(question) > maxQuestionLen {
		panic(ufmt.Sprintf("question too long: %d > %d bytes", len(question), maxQuestionLen))
	}

	// Security check: options string must not exceed 400 bytes.
	if len(options) > 400 {
		panic(ufmt.Sprintf("options string too long: %d > %d bytes", len(options), 400))
	}

	opts := parseOptions(options)

	id := polls.Size() + 1
	polls.Set(seqKey(id), &Poll{
		ID:       id,
		Creator:  caller,
		Question: question,
		Options:  opts,
		Votes:    make([]int, len(opts)),
		Height:   runtime.ChainHeight(),
		voters:   avl.NewTree(),
	})
	chain.Emit("PollCreated", "id", strconv.Itoa(id), "creator", caller.String())
	return id
}

// Vote records the caller's vote for option (1-based) in poll id.
// Each address votes once per poll, and only while the poll is open.
func Vote(cur realm, id int, option int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()

	p := mustGet(id)
	if p.Closed {
		panic("poll is closed")
	}
	if option < 1 || option > len(p.Options) {
		panic(ufmt.Sprintf("option must be between 1 and %d", len(p.Options)))
	}
	if p.voters.Has(caller.String()) {
		panic("this address already voted in this poll")
	}
	p.voters.Set(caller.String(), option-1)
	p.Votes[option-1]++
	chain.Emit("PollVoted", "id", strconv.Itoa(id), "voter", caller.String(), "option", strconv.Itoa(option))
}

// Close ends voting on poll id. Only the poll's creator can close it.
func Close(cur realm, id int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()

	p := mustGet(id)
	if p.Creator != caller {
		panic("only the poll creator can close it")
	}
	if p.Closed {
		panic("poll is already closed")
	}
	p.Closed = true
	chain.Emit("PollClosed", "id", strconv.Itoa(id))
}

// Count returns the number of polls.
func Count() int {
	return polls.Size()
}

// HasVoted reports whether addr voted in poll id.
func HasVoted(id int, addr address) bool {
	p := get(id)
	return p != nil && p.voters.Has(addr.String())
}

// Results returns copies of poll id's question, options and vote counts.
func Results(id int) (question string, options []string, votes []int, closed bool, ok bool) {
	p := get(id)
	if p == nil {
		return "", nil, nil, false, false
	}
	options = append([]string(nil), p.Options...)
	votes = append([]int(nil), p.Votes...)
	return p.Question, options, votes, p.Closed, true
}

// Render lists the latest polls, or shows one poll at path "<id>".
func Render(path string) string {
	if path != "" {
		id, err := strconv.Atoi(path)
		if err != nil || get(id) == nil {
			return "# Not found\n\nNo poll `" + path + "`.\n"
		}
		return renderPoll(get(id))
	}

	var b strings.Builder
	b.WriteString("# Polls\n\n")
	if polls.Size() == 0 {
		b.WriteString("_No polls yet. Open one with `CreatePoll`.\n_")
		return b.String()
	}
	b.WriteString(ufmt.Sprintf("%d poll(s). Newest first.\n\n", polls.Size()))
	shown := 0
	polls.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Poll)
		state := "open"
		if p.Closed {
			state = "closed"
		}
		b.WriteString(ufmt.Sprintf("- [#%d %s](:%d) · %d vote(s) · %s\n", p.ID, p.Question, p.ID, total(p), state))
		shown++
		return shown >= renderLimit
	})
	return b.String()
}

func renderPoll(p *Poll) string {
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# #%d %s\n\n", p.ID, p.Question))
	state := "Open: call `Vote` with this poll's id and an option number."
	if p.Closed {
		state = "Closed."
	}
	b.WriteString(ufmt.Sprintf("%s Opened by %s at block %d.\n\n", state, p.Creator.String(), p.Height))
	sum := total(p)
	for i, opt := range p.Options {
		filled := 0
		pct := 0
		if sum > 0 {
			filled = p.Votes[i] * barWidth / sum
			pct = p.Votes[i] * 100 / sum
		}
		bar := strings.Repeat("█", filled) + strings.Repeat("░", barWidth-filled)
		b.WriteString(ufmt.Sprintf("%d. **%s**  \n   `%s` %d vote(s), %d%%\n", i+1, opt, bar, p.Votes[i], pct))
	}
	b.WriteString(ufmt.Sprintf("\n%d vote(s) in total.\n", sum))
	return b.String()
}

func parseOptions(raw string) []string {
	parts := strings.Split(raw, "|")
	var opts []string
	seen := map[string]bool{}
	for _, part := range parts {
		o := strings.TrimSpace(part)
		if o == "" {
			continue
		}
		if len(o) > maxOptionLen {
			panic(ufmt.Sprintf("option too long: %d > %d bytes", len(o), maxOptionLen))
		}
		key := strings.ToLower(o)
		if seen[key] {
			panic("duplicate option: " + o)
		}
		seen[key] = true
		opts = append(opts, o)
	}
	if len(opts) < minOptions || len(opts) > maxOptions {
		panic(ufmt.Sprintf("a poll needs %d to %d options separated by |", minOptions, maxOptions))
	}
	return opts
}

func total(p *Poll) int {
	sum := 0
	for _, v := range p.Votes {
		sum += v
	}
	return sum
}

func get(id int) *Poll {
	v := polls.Get(seqKey(id))
	if v == nil {
		return nil
	}
	return v.(*Poll)
}

func mustGet(id int) *Poll {
	p := get(id)
	if p == nil {
		panic(ufmt.Sprintf("poll %d not found", id))
	}
	return p
}

func seqKey(id int) string {
	return ufmt.Sprintf("%010d", id)
}
