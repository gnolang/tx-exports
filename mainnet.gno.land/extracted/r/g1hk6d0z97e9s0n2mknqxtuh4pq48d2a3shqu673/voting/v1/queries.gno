package voting

import (
	"strconv"
	"strings"

	"gno.land/p/g1hk6d0z97e9s0n2mknqxtuh4pq48d2a3shqu673/togokit/v0"
)

// maxResults bounds how many candidates one page or query returns.
const maxResults = 100

// GetPoll returns a poll as JSON, or "null" when it does not exist.
func GetPoll(pollId uint64) string {
	v, ok := polls.Get(togokit.Seeds("poll", pollId))
	if !ok {
		return "null"
	}
	p := v.(*Poll)
	return `{"id":` + togokit.JSONString(strconv.FormatUint(p.Id, 10)) +
		`,"description":` + togokit.JSONString(p.Description) +
		`,"start":` + strconv.FormatInt(p.Start, 10) +
		`,"end":` + strconv.FormatInt(p.End, 10) +
		`,"candidate_count":` + togokit.JSONString(strconv.FormatUint(p.CandidateCount, 10)) +
		`,"authority":` + togokit.JSONString(p.Authority.String()) + `}`
}

// GetResults returns the candidates of a poll and their votes as JSON, at most
// 100 of them in key order. An unknown poll has no candidates.
func GetResults(pollId uint64) string {
	v, ok := polls.Get(togokit.Seeds("poll", pollId))
	if !ok {
		return "[]"
	}
	var items []string
	v.(*Poll).eachCandidate(func(c *Candidate) {
		items = append(items, `{"name":`+togokit.JSONString(c.Name)+
			`,"votes":`+togokit.JSONString(strconv.FormatUint(c.Votes, 10))+`}`)
	})
	return "[" + strings.Join(items, ",") + "]"
}

// HasVoted reports whether an address already voted in a poll.
func HasVoted(pollId uint64, voter address) bool {
	return receipts.Has(togokit.Seeds("vote", pollId, voter))
}

func (p *Poll) eachCandidate(fn func(c *Candidate)) {
	n := 0
	candidates.IterateByPrefix(togokit.Seeds(p.Id), func(key string, v any) bool {
		fn(v.(*Candidate))
		n++
		return n >= maxResults
	})
}
