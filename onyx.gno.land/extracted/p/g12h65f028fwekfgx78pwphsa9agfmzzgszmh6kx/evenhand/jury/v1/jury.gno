// Package jury records and tallies sealed votes without storing coins.
package jury

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"unicode/utf8"
)

const (
	VoteYes     = 1
	VoteNo      = 2
	VoteInvalid = 3
	MaxReason   = 280
	MaxJurors   = 32
)

type Revealed struct {
	Juror  address
	Vote   int
	Reason string
}

type Result struct {
	Done, Decisive bool
	Ruling         int
	Majority       []address
	NonRevealers   []address
	Votes          []Revealed
}

type ballot struct {
	juror  address
	hash   string
	vote   int
	reason string
}

type Case struct {
	commitEnd, revealEnd int64
	quorum               int
	ballots              []ballot
}

func NewCase(commitEnd, revealEnd int64, quorum int) *Case {
	if commitEnd >= revealEnd || quorum < 1 || quorum > MaxJurors {
		panic("invalid jury windows or quorum")
	}
	return &Case{commitEnd: commitEnd, revealEnd: revealEnd, quorum: quorum}
}

// CommitHash binds the ballot to a case and signer. Generate salts and hashes
// locally to keep the vote secret until the reveal window.
func CommitHash(domain string, juror address, vote int, reason, salt string) string {
	fields := []string{domain, string(juror), strconv.Itoa(vote), reason, salt}
	var input strings.Builder
	for _, field := range fields {
		input.WriteString(strconv.Itoa(len(field)))
		input.WriteByte(':')
		input.WriteString(field)
	}
	hash := sha256.Sum256([]byte(input.String()))
	return hex.EncodeToString(hash[:])
}

func (c *Case) find(juror address) int {
	for index, item := range c.ballots {
		if item.juror == juror {
			return index
		}
	}
	return -1
}

func (c *Case) Commit(juror address, hash string, now int64) {
	if now >= c.commitEnd {
		panic("commit window closed")
	}
	if c.find(juror) >= 0 {
		panic("already committed")
	}
	if len(c.ballots) >= MaxJurors {
		panic("jury full")
	}
	if len(hash) != 64 || hash != strings.ToLower(hash) {
		panic("invalid commitment")
	}
	if _, err := hex.DecodeString(hash); err != nil {
		panic("invalid commitment")
	}
	c.ballots = append(c.ballots, ballot{juror: juror, hash: hash})
}

func (c *Case) Reveal(domain string, juror address, vote int, reason, salt string, now int64) {
	if now < c.commitEnd || now >= c.revealEnd {
		panic("outside reveal window")
	}
	index := c.find(juror)
	if index < 0 || c.ballots[index].vote != 0 {
		panic("no unrevealed commitment")
	}
	if vote < VoteYes || vote > VoteInvalid || !utf8.ValidString(reason) ||
		strings.TrimSpace(reason) == "" || utf8.RuneCountInString(reason) > MaxReason ||
		len(salt) < 16 || len(salt) > 128 {
		panic("invalid vote, reason or salt")
	}
	if CommitHash(domain, juror, vote, reason, salt) != c.ballots[index].hash {
		panic("commitment mismatch")
	}
	c.ballots[index].vote = vote
	c.ballots[index].reason = reason
}

func (c *Case) Count() int { return len(c.ballots) }

func (c *Case) Tally(now int64) Result {
	result := Result{
		Done:         now >= c.revealEnd,
		Ruling:       VoteInvalid,
		Majority:     []address{},
		NonRevealers: []address{},
		Votes:        []Revealed{},
	}
	counts := [4]int{}
	for _, item := range c.ballots {
		if item.vote == 0 {
			if result.Done {
				result.NonRevealers = append(result.NonRevealers, item.juror)
			}
			continue
		}
		result.Votes = append(result.Votes, Revealed{item.juror, item.vote, item.reason})
		counts[item.vote]++
	}
	if !result.Done || len(result.Votes) < c.quorum {
		return result
	}
	for vote := VoteYes; vote <= VoteInvalid; vote++ {
		if counts[vote] > len(result.Votes)/2 {
			result.Decisive = true
			result.Ruling = vote
		}
	}
	if result.Decisive {
		for _, ballot := range result.Votes {
			if ballot.Vote == result.Ruling {
				result.Majority = append(result.Majority, ballot.Juror)
			}
		}
	}
	return result
}
