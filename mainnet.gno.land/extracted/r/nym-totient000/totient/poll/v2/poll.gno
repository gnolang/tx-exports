// Package poll (v2) is Totient's demo: a poll where each Google identity
// votes once, with no wallet. A vote is signed by the voter's browser session
// key and checked by the login realm's Authorize (totient/v2). v2 adds chain
// events, a transferable admin, and markdown-safe Render.
package poll

import (
	"chain"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	totient "gno.land/r/nym-totient000/totient/v2"
)

const (
	maxOptions     = 8
	maxQuestionLen = 200
	maxOptionLen   = 80
)

// Poll is one question and its tally.
type Poll struct {
	ID       int
	Question string
	Options  []string
	Counts   []int
	Closes   int64
	voters   avl.Tree // identity -> option index
}

var (
	admin        address = "g1klqw9tsk75psgmtxptw04wrdux9nlck8x3esgr"
	pendingAdmin address
	polls        []*Poll
)

// TransferAdmin offers the admin role to another address, which must accept.
func TransferAdmin(cur realm, to address) {
	if cur.Previous().Address() != admin {
		panic("poll: caller is not the admin")
	}
	if !to.IsValid() {
		panic("poll: invalid address")
	}
	pendingAdmin = to
	chain.Emit("AdminProposed", "from", admin.String(), "to", to.String())
}

// AcceptAdmin completes a hand-over. Only the offered address can call it.
func AcceptAdmin(cur realm) {
	caller := cur.Previous().Address()
	if pendingAdmin == "" || caller != pendingAdmin {
		panic("poll: no admin hand-over for this caller")
	}
	chain.Emit("AdminChanged", "from", admin.String(), "to", caller.String())
	admin = caller
	pendingAdmin = ""
}

// Admin is the address that can create polls.
func Admin() address { return admin }

// CreatePoll opens a poll with options separated by "|". Admin only.
func CreatePoll(cur realm, question, options string, durationSec int64) int {
	if cur.Previous().Address() != admin {
		panic("poll: caller is not the admin")
	}
	question = strings.TrimSpace(question)
	if !validText(question) {
		panic("poll: text must be UTF-8 without control characters")
	}
	if question == "" || len(question) > maxQuestionLen {
		panic("poll: question must be 1 to 200 bytes")
	}
	opts := strings.Split(options, "|")
	if len(opts) < 2 || len(opts) > maxOptions {
		panic("poll: need 2 to 8 options")
	}
	for i, o := range opts {
		o = strings.TrimSpace(o)
		if !validText(o) {
			panic("poll: text must be UTF-8 without control characters")
		}
		if o == "" || len(o) > maxOptionLen {
			panic("poll: each option must be 1 to 80 bytes")
		}
		opts[i] = o
	}
	if durationSec < 60 || durationSec > 30*24*3600 {
		panic("poll: duration must be 1 minute to 30 days")
	}
	p := &Poll{
		ID:       len(polls) + 1,
		Question: question,
		Options:  opts,
		Counts:   make([]int, len(opts)),
		Closes:   time.Now().Unix() + durationSec,
	}
	polls = append(polls, p)
	chain.Emit("PollCreated", "id", strconv.Itoa(p.ID), "closes", strconv.FormatInt(p.Closes, 10))
	return p.ID
}

// VoteAction is the action string a voter's session key signs.
func VoteAction(pollID, option int) string {
	return "vote:" + strconv.Itoa(pollID) + ":" + strconv.Itoa(option)
}

// Vote records one vote per Google identity. The session key must have
// signed VoteAction(pollID, option) with its next sequence number.
func Vote(cur realm, pollID, option int, sessionPubHex string, seq int64, sigHex string) string {
	p := mustOpenOption(pollID, option)
	id := totient.Authorize(cross(cur), sessionPubHex, VoteAction(pollID, option), seq, sigHex)
	recordVote(p, pollID, option, id, "session")
	return id
}

// VoteWithWallet records one vote for the Google identity linked to the
// calling wallet (totient.LinkWallet / IdentityOf).
func VoteWithWallet(cur realm, pollID, option int) string {
	p := mustOpenOption(pollID, option)
	id, ok := totient.IdentityOf(cur.Previous().Address())
	if !ok {
		panic("poll: this wallet is not linked to a Google identity")
	}
	recordVote(p, pollID, option, id, "wallet")
	return id
}

func mustOpenOption(pollID, option int) *Poll {
	p := get(pollID)
	if time.Now().Unix() >= p.Closes {
		panic("poll: poll is closed")
	}
	if option < 0 || option >= len(p.Options) {
		panic("poll: no such option")
	}
	return p
}

func recordVote(p *Poll, pollID, option int, id, via string) {
	if p.voters.Has(id) {
		panic("poll: this Google account already voted")
	}
	p.voters.Set(id, option)
	p.Counts[option]++
	chain.Emit("Voted", "poll", strconv.Itoa(pollID), "option", strconv.Itoa(option), "identity", id, "via", via)
}

// HasVoted reports whether identity voted in poll pollID.
func HasVoted(pollID int, identity string) bool {
	return get(pollID).voters.Has(identity)
}

// Results returns the options and their counts.
func Results(pollID int) ([]string, []int) {
	p := get(pollID)
	return append([]string{}, p.Options...), append([]int{}, p.Counts...)
}

// Count returns the number of polls; IDs run from 1 to Count().
func Count() int { return len(polls) }

// JSON describes poll pollID for apps: id, question, options, counts, the
// closing time (Unix seconds) and whether it is open now.
func JSON(pollID int) string {
	p := get(pollID)
	out := `{"id":` + strconv.Itoa(p.ID) + `,"question":` + jsonString(p.Question) + `,"options":[`
	for i, o := range p.Options {
		if i > 0 {
			out += ","
		}
		out += jsonString(o)
	}
	out += `],"counts":[`
	for i, c := range p.Counts {
		if i > 0 {
			out += ","
		}
		out += strconv.Itoa(c)
	}
	open := "false"
	if time.Now().Unix() < p.Closes {
		open = "true"
	}
	return out + `],"closes":` + strconv.FormatInt(p.Closes, 10) + `,"open":` + open + `}`
}

// validText refuses invalid UTF-8, C0 and C1 controls, bidi overrides and
// zero-width characters, which could disguise a question or an option.
func validText(s string) bool {
	if !utf8.ValidString(s) {
		return false
	}
	for _, c := range s {
		if c < 0x20 || (c >= 0x7f && c <= 0x9f) || (c >= 0x200b && c <= 0x200f) ||
			(c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069) || c == 0xfeff {
			return false
		}
	}
	return true
}

// jsonString quotes s as a JSON string. s is valid UTF-8 from a transaction
// argument; quotes, backslashes and control characters are escaped.
func jsonString(s string) string {
	const hexd = "0123456789abcdef"
	out := make([]byte, 0, len(s)+2)
	out = append(out, '"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"' || c == '\\':
			out = append(out, '\\', c)
		case c < 0x20 || c == 0x7f:
			out = append(out, '\\', 'u', '0', '0', hexd[c>>4], hexd[c&0xf])
		default:
			out = append(out, c)
		}
	}
	return string(append(out, '"'))
}

func get(id int) *Poll {
	if id < 1 || id > len(polls) {
		panic("poll: no such poll")
	}
	return polls[id-1]
}

// Render lists every poll with its tally.
func Render(path string) string {
	out := "# Totient demo poll\n\nOne vote per Google account, no wallet needed. Votes are verified on chain.\n\n"
	if len(polls) == 0 {
		return out + "No polls yet.\n"
	}
	now := time.Now().Unix()
	for i := len(polls) - 1; i >= 0; i-- {
		p := polls[i]
		state := "open"
		if now >= p.Closes {
			state = "closed"
		}
		out += "## " + strconv.Itoa(p.ID) + ". " + sanitize.InlineText(p.Question) + " (" + state + ")\n\n| Option | Votes |\n| --- | --- |\n"
		for j, o := range p.Options {
			out += "| " + sanitize.TableCell(o) + " | " + strconv.Itoa(p.Counts[j]) + " |\n"
		}
		out += "\n"
	}
	return out
}
