package hush

import (
	"strconv"
	"strings"
	"time"
)

// Render shows the groups and polls: "" for the overview, "group/<id>" and "poll/<id>".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 {
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err == nil && parts[0] == "group" && id >= 1 && id <= uint64(len(groups)) {
			return renderGroup(groups[id-1])
		}
		if err == nil && parts[0] == "poll" && id >= 1 && id <= uint64(len(polls)) {
			return renderPoll(polls[id-1])
		}
		return "# Not found\n\n[Back to Hush](" + home() + ")\n"
	}
	return renderHome()
}

func home() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Hush\n\nAnonymous polls for groups on gno.land. Members prove with a zero-knowledge proof (Semaphore) that they belong to the group, without saying who they are; each member votes once per poll.\n\n")
	b.WriteString("Make an identity, join and vote with the [Hush client](" + ClientURL + ").\n\n")
	b.WriteString("## Polls\n\n")
	if len(polls) == 0 {
		b.WriteString("No polls yet.\n\n")
	} else if len(polls) > shown {
		b.WriteString("The latest " + strconv.Itoa(shown) + " of " + strconv.Itoa(len(polls)) + ".\n\n")
	}
	for i := len(polls) - 1; i >= 0 && i >= len(polls)-shown; i-- {
		p := polls[i]
		b.WriteString("- [" + escape(p.question) + "](" + home() + ":poll/" + utoa(p.id) + ") — " + status(p) + ", " + strconv.Itoa(votes(p)) + " votes\n")
	}
	b.WriteString("\n## Groups\n\n")
	if len(groups) == 0 {
		b.WriteString("No groups yet.\n")
	} else if len(groups) > shown {
		b.WriteString("The latest " + strconv.Itoa(shown) + " of " + strconv.Itoa(len(groups)) + ".\n\n")
	}
	for i := len(groups) - 1; i >= 0 && i >= len(groups)-shown; i-- {
		g := groups[i]
		b.WriteString("- [" + escape(g.name) + "](" + home() + ":group/" + utoa(g.id) + ") — " + strconv.Itoa(g.tree.Size()) + " members, " + kind(g) + "\n")
	}
	return b.String()
}

func renderGroup(g *group) string {
	var b strings.Builder
	b.WriteString("# " + escape(g.name) + "\n\n")
	b.WriteString("Group " + utoa(g.id) + ": " + strconv.Itoa(g.tree.Size()) + " members, " + kind(g) + ", admin " + g.admin.String() + ".\n\n")
	if g.open {
		b.WriteString("Join with the [Hush client](" + ClientURL + "#v=2&group=" + utoa(g.id) + "): it makes your identity in the browser and sends only its commitment. An open group takes one commitment per address, which does not stop one person with many addresses; for one person, one vote, use a group whose admin adds the members.\n\n")
	}
	b.WriteString("## Polls\n\n")
	if len(g.polls) == 0 {
		b.WriteString("No polls yet.\n")
	}
	for _, id := range reversed(lastN(g.polls, shown)) {
		p := polls[id-1]
		b.WriteString("- [" + escape(p.question) + "](" + home() + ":poll/" + utoa(p.id) + ") — " + status(p) + "\n")
	}
	return b.String()
}

func renderPoll(p *poll) string {
	var b strings.Builder
	g := groups[p.group-1]
	_, members, _, started := p.snapshot()
	b.WriteString("# " + escape(p.question) + "\n\n")
	b.WriteString("Poll " + utoa(p.id) + " in [" + escape(g.name) + "](" + home() + ":group/" + utoa(g.id) + "). ")
	if !started {
		b.WriteString("It starts " + stamp(p.starts) + " and closes " + stamp(p.ends) + ". It is for the members who join the group before it starts: " + strconv.Itoa(g.tree.Size()) + " so far.")
		if g.open {
			b.WriteString(" [Join with the Hush client](" + ClientURL + "#v=2&group=" + utoa(g.id) + ").")
		}
		b.WriteString("\n\n")
	} else {
		b.WriteString("For the " + strconv.Itoa(members) + " members who had joined when it started. " + capitalize(status(p)) + ".\n\n")
	}
	total := votes(p)
	b.WriteString("| Option | Votes | |\n|---|---:|---|\n")
	for i, o := range p.options {
		bar := ""
		if total > 0 {
			bar = strings.Repeat("█", p.tally[i]*20/total)
		}
		b.WriteString("| " + escape(o) + " | " + strconv.Itoa(p.tally[i]) + " | " + bar + " |\n")
	}
	if started {
		b.WriteString("\n" + strconv.Itoa(total) + " of " + strconv.Itoa(members) + " members have voted.")
		if time.Now().Before(p.ends) {
			b.WriteString(" [Vote with the Hush client](" + ClientURL + "#v=2&poll=" + utoa(p.id) + ").")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// shown is how many polls or groups a page lists.
const shown = 20

func reversed(ids []uint64) []uint64 {
	out := make([]uint64, len(ids))
	for i, id := range ids {
		out[len(ids)-1-i] = id
	}
	return out
}

func votes(p *poll) int {
	n := 0
	for _, c := range p.tally {
		n += c
	}
	return n
}

func status(p *poll) string {
	now := time.Now()
	switch {
	case now.Before(p.starts):
		return "starts " + stamp(p.starts)
	case now.Before(p.ends):
		return "open until " + stamp(p.ends)
	default:
		return "closed " + stamp(p.ends)
	}
}

func capitalize(s string) string { return strings.ToUpper(s[:1]) + s[1:] }

func kind(g *group) string {
	if g.open {
		return "open to anyone"
	}
	return "members added by the admin"
}

// escape keeps user text from adding links (bare URLs included), images or tables to the page.
func escape(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)", "|", "\\|", "<", "&lt;", ">", "&gt;", "*", "\\*", "_", "\\_", "`", "\\`", "!", "\\!", "#", "\\#", "://", ":&#47;&#47;", "www.", "www&#46;")
	return r.Replace(s)
}
