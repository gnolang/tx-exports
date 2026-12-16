package voting

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1hk6d0z97e9s0n2mknqxtuh4pq48d2a3shqu673/togokit/v0"
)

const (
	pkgPath  = "gno.land/r/g1hk6d0z97e9s0n2mknqxtuh4pq48d2a3shqu673/voting/v1"
	pageSize = 20
)

// Render serves the gnoweb pages: the poll list (""), one poll ("polls/<id>")
// and "about".
func Render(path string) string {
	route, page := togokit.SplitPage(path)
	switch {
	case route == "" || route == "polls":
		return renderIndex(page)
	case route == "about":
		return renderAbout()
	case strings.HasPrefix(route, "polls/"):
		id, err := strconv.ParseUint(route[len("polls/"):], 10, 64)
		if err != nil {
			return notFound()
		}
		return renderPoll(id)
	}
	return notFound()
}

func renderIndex(page int) string {
	var sb strings.Builder
	sb.WriteString("# Voting\n\n")
	if togoUnfinished {
		sb.WriteString("> **Incomplete logic:** some instructions of this realm have no logic yet.\n\n")
	}
	sb.WriteString("On-chain polls with one vote per address. ")
	sb.WriteString("[Open a poll](" + newPollLink() + ")")
	sb.WriteString(" · [About](" + togokit.PageLink(pkgPath, "about") + ")\n\n")

	total := polls.Size()
	if total == 0 {
		sb.WriteString("No polls yet.\n")
		return sb.String()
	}
	var rows [][]string
	polls.Page((page-1)*pageSize, pageSize, func(key string, v any) bool {
		p := v.(*Poll)
		rows = append(rows, []string{
			"[" + togokit.Escape(p.Description) + "](" + togokit.PageLink(pkgPath, "polls/"+strconv.FormatUint(p.Id, 10)) + ")",
			p.status(),
			strconv.FormatUint(p.CandidateCount, 10),
			formatTime(p.End),
		})
		return false
	})
	sb.WriteString(togokit.Table([]string{"Poll", "Status", "Candidates", "Ends"}, rows))
	sb.WriteString("\nPolls: " + strconv.Itoa(total) + " · Votes: " + strconv.Itoa(receipts.Size()) + "\n\n")
	sb.WriteString(togokit.Pager(pkgPath, "", page, pageSize, total))
	return sb.String()
}

// newPollLink prefills a free poll id and a window of one week from now.
func newPollLink() string {
	id := uint64(polls.Size()) + 1
	for i := 0; i < 20 && polls.Has(togokit.Seeds("poll", id)); i++ {
		id++
	}
	now := time.Now().Unix()
	return togokit.TxLink(pkgPath, "InitializePoll",
		"pollId", strconv.FormatUint(id, 10),
		"start", strconv.FormatInt(now, 10),
		"end", strconv.FormatInt(now+7*24*3600, 10),
	)
}

func renderPoll(id uint64) string {
	v, ok := polls.Get(togokit.Seeds("poll", id))
	if !ok {
		return notFound()
	}
	p := v.(*Poll)
	pollId := strconv.FormatUint(p.Id, 10)
	open := p.isOpen()

	var sb strings.Builder
	sb.WriteString("# " + togokit.Escape(p.Description) + "\n\n")
	sb.WriteString("**" + p.status() + "** · from " + formatTime(p.Start) + " to " + formatTime(p.End) + "\n\n")

	var total uint64
	p.eachCandidate(func(c *Candidate) { total = togokit.AddU64(total, c.Votes) })
	var rows [][]string
	p.eachCandidate(func(c *Candidate) {
		percent := "0%"
		if total > 0 {
			percent = strconv.Itoa(int(float64(c.Votes)/float64(total)*100+0.5)) + "%"
		}
		action := ""
		if open {
			action = "[Vote](" + togokit.TxLink(pkgPath, "Vote", "pollId", pollId, "candidate", c.Name) + ")"
		}
		rows = append(rows, []string{
			togokit.Escape(c.Name),
			strconv.FormatUint(c.Votes, 10),
			percent,
			action,
		})
	})
	if len(rows) == 0 {
		sb.WriteString("No candidates yet.\n\n")
	} else {
		sb.WriteString(togokit.Table([]string{"Candidate", "Votes", "Share", ""}, rows) + "\n")
		if p.CandidateCount > maxResults {
			sb.WriteString("Only the first " + strconv.Itoa(maxResults) + " candidates are shown.\n\n")
		}
	}

	sb.WriteString("Poll " + pollId + ", created by " + p.Authority.String() + "\n\n")
	if time.Now().Unix() <= p.End {
		sb.WriteString("[Add a candidate](" + togokit.TxLink(pkgPath, "AddCandidate", "pollId", pollId) + ") (poll creator only) · ")
	}
	sb.WriteString("[All polls](" + togokit.PageLink(pkgPath, "") + ")\n")
	return sb.String()
}

func renderAbout() string {
	return "# About this realm\n\n" +
		"This is an Anchor (Solana) voting program ported to Gno.land with TOGO v0.1.0.\n\n" +
		"- Source IDL: `voting` v0.1.0, in `examples/voting-anchor`\n" +
		"- Anchor's PDA seeds became storage keys, and its signer and has_one checks became caller checks\n" +
		"- The port added one vote per address, length limits and a check that a poll ends after it starts\n" +
		"- Everything stored here is public, and the code is unaudited\n\n" +
		"[TOGO on GitHub](https://github.com/moudybk1/togo) · [All polls](" + togokit.PageLink(pkgPath, "") + ")\n"
}

func notFound() string {
	return "# Not found\n\n[All polls](" + togokit.PageLink(pkgPath, "") + ")\n"
}

func (p *Poll) status() string {
	now := time.Now().Unix()
	if now < p.Start {
		return "Not started"
	}
	if now > p.End {
		return "Ended"
	}
	return "Open"
}

func formatTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}
