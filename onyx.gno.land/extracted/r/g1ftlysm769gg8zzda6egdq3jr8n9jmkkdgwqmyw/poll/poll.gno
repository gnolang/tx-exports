// Package poll is a simple on-chain poll. Anyone can create a poll with 2-6 options;
// every account can vote once per poll; the creator can close it. No funds are involved.
//
// One vote per account is not sybil-resistant: anyone can make more accounts.
// Use it for friendly votes, not for decisions that matter.
package poll

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxQuestionLen = 140
	maxOptionLen   = 60
	minOptions     = 2
	maxOptions     = 6
	listLimit      = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errQuestion  = "question must be 1-140 printable characters"
	errOptions   = "give 2-6 options separated by |, each 1-60 printable characters"
	errUnknown   = "unknown poll"
	errClosed    = "poll is closed"
	errBadOption = "option must be a number from 1 to the number of options"
	errVoted     = "this account has already voted in this poll"
	errNotOwner  = "only the poll creator can close it"
	errNotClosed = "poll is already closed"
)

// Poll is one question with a fixed set of options.
type Poll struct {
	id       int
	owner    address
	question string
	options  []string
	votes    []int
	total    int
	voters   avl.Tree // voter address string -> int (1-based option chosen)
	closed   bool
}

// polls[i] has id i+1.
var polls []*Poll

// CreatePoll opens a poll owned by the caller and returns its id.
// options is a list separated by |, for example "Yes|No|Not sure".
func CreatePoll(cur realm, question, options string) int {
	question = strings.TrimSpace(question)
	if question == "" || len(question) > maxQuestionLen || !cleanText(question) {
		panic(errQuestion)
	}
	list := splitOptions(options)
	if len(list) < minOptions || len(list) > maxOptions {
		panic(errOptions)
	}
	for _, o := range list {
		if o == "" || len(o) > maxOptionLen || !cleanText(o) {
			panic(errOptions)
		}
	}
	id := len(polls) + 1
	polls = append(polls, &Poll{
		id:       id,
		owner:    cur.Previous().Address(),
		question: question,
		options:  list,
		votes:    make([]int, len(list)),
	})
	return id
}

// Vote records the caller's choice. option is 1-based. Each account votes once per poll.
func Vote(cur realm, id, option int) {
	p := mustGet(id)
	if p.closed {
		panic(errClosed)
	}
	if option < 1 || option > len(p.options) {
		panic(errBadOption)
	}
	key := cur.Previous().Address().String()
	if p.voters.Get(key) != nil {
		panic(errVoted)
	}
	p.voters.Set(key, option)
	p.votes[option-1]++
	p.total++
}

// ClosePoll stops further voting. Only the creator can close a poll.
func ClosePoll(cur realm, id int) {
	p := mustGet(id)
	if cur.Previous().Address() != p.owner {
		panic(errNotOwner)
	}
	if p.closed {
		panic(errNotClosed)
	}
	p.closed = true
}

// PollCount returns how many polls exist.
func PollCount() int {
	return len(polls)
}

// PollJSON returns poll id as a JSON object string (read-only).
func PollJSON(id int) string {
	return mustGet(id).json()
}

// ListJSON returns the newest polls (at most 20) as a JSON array string.
func ListJSON() string {
	out := "["
	shown := 0
	for i := len(polls) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += polls[i].json()
		shown++
	}
	return out + "]"
}

// Render shows the poll list at the root path and one poll at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(polls) {
		return "# Poll not found\n\nUse a numeric poll id, for example `:1`.\n"
	}
	return renderPoll(polls[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Poll {
	if id < 1 || id > len(polls) {
		panic(errUnknown)
	}
	return polls[id-1]
}

func (p *Poll) state() string {
	if p.closed {
		return "closed"
	}
	return "open"
}

func (p *Poll) json() string {
	opts := "["
	votes := "["
	for i, o := range p.options {
		if i > 0 {
			opts += ","
			votes += ","
		}
		opts += jsonString(o)
		votes += strconv.Itoa(p.votes[i])
	}
	return "{" +
		`"id":` + strconv.Itoa(p.id) + "," +
		`"owner":` + jsonString(p.owner.String()) + "," +
		`"question":` + jsonString(p.question) + "," +
		`"options":` + opts + "]," +
		`"votes":` + votes + "]," +
		`"total":` + strconv.Itoa(p.total) + "," +
		`"status":` + jsonString(p.state()) +
		"}"
}

func renderList() string {
	out := "# Polls\n\n"
	if len(polls) == 0 {
		return out + "No polls yet.\n"
	}
	shown := 0
	for i := len(polls) - 1; i >= 0 && shown < listLimit; i-- {
		p := polls[i]
		out += "- **#" + strconv.Itoa(p.id) + "** " + escape(p.question) + " - " + p.state() + ", " + strconv.Itoa(p.total) + " vote(s)\n"
		shown++
	}
	return out
}

func renderPoll(p *Poll) string {
	out := "# " + escape(p.question) + "\n\n**Status:** " + p.state() + " - " + strconv.Itoa(p.total) + " vote(s)\n\n"
	for i, o := range p.options {
		pct := 0
		if p.total > 0 {
			pct = p.votes[i] * 100 / p.total
		}
		filled := pct / 5
		out += strconv.Itoa(i+1) + ". " + escape(o) + " - " + strconv.Itoa(p.votes[i]) + " (" + strconv.Itoa(pct) + "%)\n\n"
		out += "`" + strings.Repeat("#", filled) + strings.Repeat("-", 20-filled) + "`\n\n"
	}
	return out
}

// splitOptions cuts s at every | and trims each part.
func splitOptions(s string) []string {
	var parts []string
	start := 0
	for i := 0; i <= len(s); i++ {
		if i == len(s) || s[i] == '|' {
			parts = append(parts, strings.TrimSpace(s[start:i]))
			start = i + 1
		}
	}
	return parts
}

// cleanText rejects control characters (and DEL), so values can sit safely in JSON and Markdown.
func cleanText(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] == 0x7f {
			return false
		}
	}
	return true
}

// escape stops user text from turning into Markdown formatting or links.
func escape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\', '`', '*', '_', '[', ']', '<', '>', '#', '|':
			out += "\\"
		}
		out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
	}
	return out
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		default:
			out += s[i : i+1]
		}
	}
	return out + `"`
}
