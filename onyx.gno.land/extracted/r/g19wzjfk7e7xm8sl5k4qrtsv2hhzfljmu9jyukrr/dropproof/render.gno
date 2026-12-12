package dropproof

import (
	"strconv"
	"strings"
	"time"
)

// Render serves the realm's pages on gnoweb:
//
//	""          home: what DropProof is, totals and the latest projects
//	"p/<id>"    one project with its milestones, files and history
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "p/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "p/"))
		if err != nil {
			return notFound()
		}
		v := projects.Get(projectKey(id))
		if v == nil {
			return notFound()
		}
		return renderProject(v.(*Project))
	default:
		return notFound()
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# DropProof\n\n")
	b.WriteString("Deliver with confidence. Pay with proof.\n\n")
	b.WriteString("Milestone escrow for freelance work. The client locks GNOT per milestone in this realm, the freelancer records the SHA-256 hash of each delivered file, and the realm pays out on approval. A matching hash proves which file was delivered and when; it does not judge the quality of the work.\n\n")
	b.WriteString("**" + strconv.Itoa(ProjectCount()) + "** projects · **" + formatGNOT(totalHeld) + "** in escrow · **" + formatGNOT(totalPaid) + "** settled\n\n")
	b.WriteString("## Latest projects\n\n")
	if projects.Size() == 0 {
		b.WriteString("No projects yet.\n")
		return b.String()
	}
	b.WriteString("| # | Project | Status | Milestones | Total |\n|---|---|---|---|---|\n")
	shown := 0
	projects.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Project)
		var total int64
		done := 0
		for _, m := range p.Milestones {
			total += m.Amount
			if isFinal(m.State) {
				done++
			}
		}
		b.WriteString("| " + strconv.Itoa(p.ID) + " | [" + escape(p.Title) + "](" + realmURL("p/"+strconv.Itoa(p.ID)) + ") | " +
			p.Status + " | " + strconv.Itoa(done) + "/" + strconv.Itoa(len(p.Milestones)) + " closed | " + formatGNOT(total) + " |\n")
		shown++
		return shown >= 20
	})
	return b.String()
}

func renderProject(p *Project) string {
	var b strings.Builder
	b.WriteString("# " + escape(p.Title) + "\n\n")
	if p.Description != "" {
		b.WriteString(escape(p.Description) + "\n\n")
	}
	b.WriteString("Project " + strconv.Itoa(p.ID) + " · **" + p.Status + "** · review window " + formatDuration(p.ReviewWindow) + "\n\n")
	b.WriteString("- Client: `" + p.Client.String() + "`\n")
	b.WriteString("- Freelancer: `" + p.Freelancer.String() + "`\n")
	if p.Arbiter != "" {
		b.WriteString("- Arbiter: `" + p.Arbiter.String() + "`\n")
	}
	b.WriteString("\n## Milestones\n\n")
	for _, m := range p.Milestones {
		b.WriteString("### " + strconv.Itoa(m.Index+1) + ". " + escape(m.Title) + " · " + formatGNOT(m.Amount) + " · " + m.State + "\n\n")
		if len(m.Submissions) > 0 {
			s := m.Submissions[len(m.Submissions)-1]
			b.WriteString("Latest file: " + escape(s.FileName) + " (" + strconv.FormatInt(s.Size, 10) + " bytes), block " +
				strconv.FormatInt(s.Height, 10) + ", " + fmtTime(s.SubmittedAt) + "\n\n")
			b.WriteString("SHA-256: `" + s.SHA256 + "`\n\n")
		}
		if m.Dispute != nil {
			b.WriteString("Disputed: " + escape(m.Dispute.Reason) + "\n\n")
		}
		if isFinal(m.State) {
			b.WriteString("Paid " + formatGNOT(m.ToFreelancer) + " to the freelancer and " + formatGNOT(m.ToClient) + " to the client.\n\n")
		}
	}
	b.WriteString("## History\n\n| Block | Time | Event | Milestone | By |\n|---|---|---|---|---|\n")
	for i := len(p.Events) - 1; i >= 0; i-- {
		e := p.Events[i]
		ms := "-"
		if e.Milestone >= 0 {
			ms = strconv.Itoa(e.Milestone + 1)
		}
		b.WriteString("| " + strconv.FormatInt(e.Height, 10) + " | " + fmtTime(e.Time) + " | " + e.Kind + " | " + ms + " | " + shortAddr(e.Actor) + " |\n")
	}
	b.WriteString("\n[All projects](" + realmURL("") + ")\n")
	return b.String()
}

func notFound() string {
	return "# Not found\n\n[Back to DropProof](" + realmURL("") + ")\n"
}

// selfPath is this realm's path without the domain, e.g. /r/tavern/dropproof.
var selfPath string

func init(cur realm) {
	selfPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

func realmURL(sub string) string {
	if sub == "" {
		return selfPath
	}
	return selfPath + ":" + sub
}

func fmtTime(t time.Time) string {
	return t.UTC().Format("2006-01-02 15:04 UTC")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escape keeps user text from breaking out of the markdown around it.
func escape(s string) string {
	r := strings.NewReplacer(
		"\n", " ", "|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "`", "'",
	)
	return r.Replace(s)
}
