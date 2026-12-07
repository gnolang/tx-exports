// Package ballot is a sealed-ballot poll built on sealwax: votes are sealed
// during the commit phase (nobody, not even the poll creator, can see the
// running tally), opened during the reveal phase and tallied once the round
// closes. It kills bandwagon effects and last-minute tactical voting.
//
// Honest scope note: revealed votes are public (they are transaction
// arguments). Commit–reveal hides votes *until the reveal phase*; it is not
// an anonymous ballot.
package ballot

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1d26su85r8rxtr4lwjz4vlecektqqknlet2ez60/sealwax/v1"
	"gno.land/p/nt/avl/v0"
)

const (
	MinOptions     = 2
	MaxOptions     = 8
	MaxQuestionLen = 140
	MaxOptionLen   = 60
	MaxWindow      = 200_000 // blocks per phase (~9 days at ~4 s/block)
	MaxVoters      = 500
)

type poll struct {
	id        int
	creator   address
	question  string
	options   []string
	voters    map[address]bool // optional allowlist; nil = open to everyone
	round     *sealwax.Round
	createdAt int64
}

var (
	polls  avl.Tree // pollKey(id) -> *poll
	nextID int
)

// NewPoll opens a poll. options are separated by ";" (2-8 options).
// voters is an optional allowlist of addresses separated by commas or spaces
// (empty = anyone may vote; seats are then first come, first served).
// Voting (sealing) is open for commitBlocks blocks, then revealing for
// revealBlocks blocks.
func NewPoll(cur realm, question, options, voters string, commitBlocks, revealBlocks int64) int {
	rejectCoins(cur)
	question = strings.TrimSpace(question)
	if question == "" || len(question) > MaxQuestionLen {
		panic("question must be 1-" + strconv.Itoa(MaxQuestionLen) + " bytes")
	}
	opts := parseOptions(options)
	allow := parseVoters(voters)
	checkWindow(commitBlocks, revealBlocks)

	nextID++
	id := nextID
	h := height()
	round, err := sealwax.NewRound(0, cur, strconv.Itoa(id), sealwax.Config{
		CommitEnd:     h + commitBlocks,
		RevealEnd:     h + commitBlocks + revealBlocks,
		MaxEntries:    MaxVoters,
		MaxValueLen:   1,
		AllowRecommit: true, // voters may change their mind while sealing is open
	})
	if err != nil {
		panic(err)
	}
	p := &poll{
		id:        id,
		creator:   cur.Previous().Address(),
		question:  question,
		options:   opts,
		voters:    allow,
		round:     round,
		createdAt: h,
	}
	polls.Set(pollKey(id), p)
	chain.Emit("PollCreated", "id", strconv.Itoa(id), "round", round.ID(), "creator", string(p.creator))
	return id
}

// Vote seals (or re-seals) the caller's vote. seal = sha256 of
// "sealwax/v1|<round>|<your address>|1|<option number>|<salt>" in hex.
func Vote(cur realm, pollID int, seal string) {
	rejectCoins(cur)
	p := mustPoll(pollID)
	if !p.canVote(cur.Previous().Address()) {
		panic("not on this poll's voter list")
	}
	if err := p.round.Commit(0, cur, seal); err != nil {
		panic(err)
	}
	chain.Emit("VoteSealed", "id", strconv.Itoa(pollID), "voter", string(cur.Previous().Address()))
}

// Reveal opens the caller's sealed vote. option is 1-based.
func Reveal(cur realm, pollID int, option int, salt string) {
	rejectCoins(cur)
	p := mustPoll(pollID)
	if option < 1 || option > len(p.options) {
		panic("option must be between 1 and " + strconv.Itoa(len(p.options)))
	}
	if _, err := p.round.Reveal(0, cur, strconv.Itoa(option), salt); err != nil {
		panic(err)
	}
	// The option is deliberately not in the event (it is still visible in the
	// transaction's arguments: opened votes are public).
	chain.Emit("VoteOpened", "id", strconv.Itoa(pollID), "voter", string(cur.Previous().Address()))
}

// RoundID returns the sealwax round ID of a poll (needed to build a seal).
func RoundID(pollID int) string { return mustPoll(pollID).round.ID() }

// Tally returns per-option counts (index 0 = option 1) and whether the
// result is final. Counts are only returned once the poll is closed.
func Tally(pollID int) (counts []int, final bool) {
	p := mustPoll(pollID)
	if !p.round.IsClosed() {
		return nil, false
	}
	return p.tally(), true
}

func (p *poll) tally() []int {
	counts := make([]int, len(p.options))
	for _, e := range p.round.Opened() {
		n, err := strconv.Atoi(e.Value)
		if err == nil && n >= 1 && n <= len(counts) {
			counts[n-1]++
		}
	}
	return counts
}

func (p *poll) canVote(who address) bool {
	return p.voters == nil || p.voters[who]
}

// IsOpenPoll reports whether anyone may vote (no allowlist).
func IsOpenPoll(pollID int) bool { return mustPoll(pollID).voters == nil }

func parseVoters(s string) map[address]bool {
	fields := strings.FieldsFunc(s, func(r rune) bool { return r == ',' || r == ' ' || r == '\n' || r == ';' })
	if len(fields) == 0 {
		return nil
	}
	if len(fields) > MaxVoters {
		panic("at most " + strconv.Itoa(MaxVoters) + " voters")
	}
	m := map[address]bool{}
	for _, f := range fields {
		a := address(f)
		if !a.IsValid() {
			panic("invalid voter address: " + f)
		}
		m[a] = true
	}
	return m
}

func rejectCoins(cur realm) {
	if cur.Previous().IsUserCall() && len(unsafe.OriginSend()) > 0 {
		panic("this function does not accept coins")
	}
}

func parseOptions(s string) []string {
	raw := strings.Split(s, ";")
	if len(raw) < MinOptions || len(raw) > MaxOptions {
		panic("need " + strconv.Itoa(MinOptions) + "-" + strconv.Itoa(MaxOptions) + " options separated by ';'")
	}
	seen := map[string]bool{}
	out := make([]string, 0, len(raw))
	for _, o := range raw {
		o = strings.TrimSpace(o)
		if o == "" || len(o) > MaxOptionLen {
			panic("each option must be 1-" + strconv.Itoa(MaxOptionLen) + " bytes")
		}
		k := strings.ToLower(o)
		if seen[k] {
			panic("duplicate option: " + o)
		}
		seen[k] = true
		out = append(out, o)
	}
	return out
}

func checkWindow(commitBlocks, revealBlocks int64) {
	if commitBlocks < 1 || commitBlocks > MaxWindow || revealBlocks < 1 || revealBlocks > MaxWindow {
		panic("phase lengths must be 1-" + strconv.Itoa(MaxWindow) + " blocks")
	}
}

func mustPoll(id int) *poll {
	v := polls.Get(pollKey(id))
	if v == nil {
		panic("poll not found")
	}
	return v.(*poll)
}

func pollKey(id int) string {
	s := strconv.Itoa(id)
	return strings.Repeat("0", 8-len(s)) + s
}
