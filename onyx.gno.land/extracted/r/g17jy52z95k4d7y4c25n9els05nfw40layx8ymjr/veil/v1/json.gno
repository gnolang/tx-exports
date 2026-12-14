package veil

import (
	"strconv"
	"strings"
	"time"
)

// StatsJSON returns live protocol metrics for RPC / Web / MCP clients.
func StatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"totalProposals":`)
	b.WriteString(strconv.FormatUint(totalProposals, 10))
	b.WriteString(`,"totalVotesVerified":`)
	b.WriteString(strconv.FormatUint(totalVotesVerified, 10))
	b.WriteString(`,"totalVerifiers":`)
	b.WriteString(strconv.FormatUint(totalVerifiers, 10))
	b.WriteString(`,"totalCustomVerified":`)
	b.WriteString(strconv.FormatUint(totalCustomVerified, 10))
	b.WriteString(`,"chainTimeUnix":`)
	b.WriteString(strconv.FormatInt(time.Now().Unix(), 10))
	b.WriteString(`}`)
	return b.String()
}

// ListProposalsJSON returns up to 25 proposals as a JSON array.
func ListProposalsJSON() string {
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(`[`)
	count := 0
	proposals.ReverseIterate("", "", func(_ string, v any) bool {
		if count >= 25 {
			return true
		}
		if count > 0 {
			b.WriteString(`,`)
		}
		p := v.(*Proposal)
		st := "OPEN"
		if now > p.DeadlineAt {
			st = "CLOSED"
		}
		b.WriteString(`{"id":`)
		b.WriteString(strconv.FormatUint(p.ID, 10))
		b.WriteString(`,"title":`)
		b.WriteString(jsonStr(p.Title))
		b.WriteString(`,"status":`)
		b.WriteString(jsonStr(st))
		b.WriteString(`,"merkleRoot":`)
		b.WriteString(jsonStr(p.MerkleRoot))
		b.WriteString(`,"voterCount":`)
		b.WriteString(strconv.Itoa(p.VoterCount))
		b.WriteString(`,"yesVotes":`)
		b.WriteString(strconv.FormatUint(p.YesVotes, 10))
		b.WriteString(`,"noVotes":`)
		b.WriteString(strconv.FormatUint(p.NoVotes, 10))
		b.WriteString(`,"abstainVotes":`)
		b.WriteString(strconv.FormatUint(p.AbstainVotes, 10))
		b.WriteString(`,"deadlineAt":`)
		b.WriteString(strconv.FormatInt(p.DeadlineAt, 10))
		b.WriteString(`}`)
		count++
		return false
	})
	b.WriteString(`]`)
	return b.String()
}

func jsonStr(s string) string {
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
