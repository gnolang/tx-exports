package court

import (
	"html"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/jury/v1"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/sys/users"
)

const packagePath = "gno.land/r/g12h65f028fwekfgx78pwphsa9agfmzzgszmh6kx/evenhand/court/v1"

func route() string { return strings.TrimPrefix(packagePath, "gno.land") }

func phase(c *courtCase, now int64) string {
	switch {
	case c.finalized:
		return "Finalized"
	case now < c.commitEnd:
		return "Commit"
	case now < c.revealEnd:
		return "Reveal"
	default:
		return "Awaiting finalization"
	}
}

func voteLabel(vote int) string {
	switch vote {
	case jury.VoteYes:
		return "YES"
	case jury.VoteNo:
		return "NO"
	default:
		return "INVALID"
	}
}

func safeLine(text string) string {
	r := strings.NewReplacer("\\", "\\\\", "[", "\\[", "]", "\\]", "*", "\\*", "_", "\\_", "`", "\\`", "|", "\\|", "\n", " ", "\r", " ")
	return r.Replace(html.EscapeString(text))
}

func jurorLabel(a address) string {
	user := users.ResolveAddress(a)
	if user == nil {
		return string(a)
	}
	name := user.Name()
	if strings.HasPrefix(name, "nym-ehdemo") {
		return safeLine(name) + " (demo)"
	}
	return safeLine(name)
}

func Render(path string) string {
	switch {
	case path == "":
		return renderDocket()
	case strings.HasPrefix(path, "case/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "case/"), 10, 64)
		if err == nil && id > 0 && id <= caseCount {
			return renderCase(id)
		}
	case strings.HasPrefix(path, "juror/"):
		a := address(strings.TrimPrefix(path, "juror/"))
		if record := lookupJuror(a); record != nil {
			return ufmt.Sprintf("[Court docket](%s)\n\n# %s\n\nStake **%d ugnot** · Pending commitments **%d**\n\nAddress `%s`",
				route(), jurorLabel(a), record.stake, record.pending, a)
		}
	}
	return "# Court page not found\n\n[Open the docket](" + route() + ")"
}

func renderDocket() string {
	var page strings.Builder
	page.WriteString("# Evenhand court\n\nJurors register before a market opens. The court publishes revealed votes and reasons.\n\n")
	registration := txlink.Realm(packagePath).NewLink("Register").SetSend("1000000ugnot").URL()
	page.WriteString("[Register as a juror](" + registration + ")\n\n## Latest cases\n\n")
	if caseCount == 0 {
		page.WriteString("No cases have opened.")
	}
	now := time.Now().Unix()
	for id := caseCount; id > 0 && caseCount-id < 20; id-- {
		c := getCase(id)
		page.WriteString(ufmt.Sprintf("- [%s](%s:case/%d) · %s\n", safeLine(c.title), route(), id, phase(c, now)))
	}
	return page.String()
}

func caseAction(label, fn string, id uint64) string {
	return "[" + label + "](" + txlink.Realm(packagePath).Call(fn, "id", caseKey(id)) + ")"
}

func renderCase(id uint64) string {
	c := getCase(id)
	now := time.Now().Unix()
	result := c.ballot.Tally(now)
	var page strings.Builder
	page.WriteString("[Court docket](" + route() + ")\n\n# " + safeLine(c.title) + "\n\n")
	page.WriteString(ufmt.Sprintf("**%s** · Quorum %d · %d sealed ballots\n\n", phase(c, now), c.quorum, c.ballot.Count()))
	page.WriteString("Rules hash `" + safeLine(c.rulesHash) + "`\n\n")
	page.WriteString("Commit ends " + time.Unix(c.commitEnd, 0).UTC().Format(time.RFC3339) +
		" · Reveal ends " + time.Unix(c.revealEnd, 0).UTC().Format(time.RFC3339) + "\n\n")
	switch phase(c, now) {
	case "Commit":
		page.WriteString(caseAction("Seal a vote", "Commit", id) + " · Generate the hash locally using domain `" +
			c.domain + "`.\n\n")
	case "Reveal":
		page.WriteString(caseAction("Reveal vote and reason", "Reveal", id) + "\n\n")
	case "Awaiting finalization":
		page.WriteString(caseAction("Finalize case", "Finalize", id) + "\n\n")
	case "Finalized":
		page.WriteString("**Ruling " + voteLabel(result.Ruling) + "**")
		if !result.Decisive {
			page.WriteString(" · quorum or majority missing")
		}
		page.WriteString("\n\n")
	}
	page.WriteString("## Recused addresses\n\n")
	c.conflicts.Iterate("", "", func(key string, _ any) bool {
		a := address(key)
		page.WriteString("- " + jurorLabel(a) + " · `" + safeLine(key) + "`\n")
		return false
	})
	page.WriteString("\n## Revealed votes\n\n")
	for _, vote := range result.Votes {
		page.WriteString("- [" + jurorLabel(vote.Juror) + "](" + route() + ":juror/" + string(vote.Juror) + ") · **" +
			voteLabel(vote.Vote) + "** · " + safeLine(vote.Reason) + "\n")
	}
	if len(result.Votes) == 0 {
		page.WriteString("No votes have been revealed.")
	}
	return page.String()
}
