package opentask

// Render serves human-readable pages on gnoweb. They are the public proof the
// website links to:
//
//	""            opportunity board
//	"p/<id>"      project, its admins, opportunities and verified contributions
//	"t/<id>"      opportunity record: status, submissions and decisions
//	"c/<id>"      verified contribution record
//	"u/<address>" contributor profile and verified history

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// base is the gnoweb URL prefix for this realm's own sub-pages, e.g.
// "/r/g1abc.../opentask:". It is read once at deploy time so the links stay
// right whichever namespace the realm is deployed under.
var base = strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land") + ":"

func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "u/"):
		return renderProfile(address(strings.TrimPrefix(path, "u/")))
	case strings.HasPrefix(path, "p/"):
		if id, ok := index(path, "p/", len(projects)); ok {
			return renderProject(projects[id])
		}
		return "# Project not found"
	case strings.HasPrefix(path, "t/"):
		if id, ok := index(path, "t/", len(tasks)); ok {
			return renderTask(tasks[id])
		}
		return "# Opportunity not found"
	case strings.HasPrefix(path, "c/"):
		if id, ok := index(path, "c/", len(contributions)); ok {
			return renderContribution(contributions[id])
		}
		return "# Contribution not found"
	}
	return renderBoard()
}

func index(path, prefix string, n int) (int, bool) {
	id, err := strconv.Atoi(strings.TrimPrefix(path, prefix))
	return id, err == nil && id >= 0 && id < n
}

func link(text, sub string) string { return "[" + esc(text) + "](" + base + sub + ")" }
func userLink(a address) string    { return "[" + a.String() + "](" + base + "u/" + a.String() + ")" }

func renderBoard() string {
	var b strings.Builder
	b.WriteString("# OpenTask\n\nDo the work. Prove your worth. Unlock opportunities.\n\n")
	b.WriteString("- Projects: " + itoa(len(projects)) + "\n")
	b.WriteString("- Opportunities: " + itoa(len(tasks)) + "\n")
	b.WriteString("- Verified contributions: " + itoa(len(contributions)) + "\n\n")
	b.WriteString("## Projects\n\n")
	if len(projects) == 0 {
		b.WriteString("No projects yet.\n")
	}
	for _, p := range projects {
		b.WriteString("- " + link(p.Name, "p/"+itoa(p.ID)) + "\n")
	}
	b.WriteString("\n## Opportunities\n\n")
	if len(tasks) == 0 {
		b.WriteString("No opportunities yet.\n")
	}
	for _, t := range tasks {
		b.WriteString(taskLine(t))
	}
	return b.String()
}

func taskLine(t *Task) string {
	line := "- " + link(t.Title, "t/"+itoa(t.ID)) + " (" + esc(projects[t.ProjectID].Name) + ", " + t.Category + ") | " + statusLabel(t)
	if t.Reward != "" {
		line += " | reward: " + esc(t.Reward)
	}
	return line + "\n"
}

func statusLabel(t *Task) string {
	if t.Overdue() {
		return "**" + string(t.Status) + " (overdue)**"
	}
	return "**" + string(t.Status) + "**"
}

func renderProject(p *Project) string {
	var b strings.Builder
	b.WriteString("# " + esc(p.Name) + "\n\n" + esc(p.Description) + "\n\n")
	for _, l := range p.Links {
		b.WriteString("- " + esc(l) + "\n")
	}
	b.WriteString("- Owner: " + userLink(p.Owner) + "\n")
	b.WriteString("- Admins: ")
	for i, a := range p.Admins {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(userLink(a))
	}
	b.WriteString("\n- Registered: " + date(p.CreatedAt) + "\n\n## Opportunities\n\n")
	n := 0
	for _, t := range tasks {
		if t.ProjectID == p.ID {
			b.WriteString(taskLine(t))
			n++
		}
	}
	if n == 0 {
		b.WriteString("None yet.\n")
	}
	b.WriteString("\n## Verified contributions\n\n")
	n = 0
	for _, c := range contributions {
		if c.ProjectID == p.ID {
			b.WriteString("- " + link(c.Title, "c/"+itoa(c.ID)) + " by " + userLink(c.Contributor) + ", " + date(c.CreatedAt) + "\n")
			n++
		}
	}
	if n == 0 {
		b.WriteString("None yet.\n")
	}
	return b.String()
}

func renderTask(t *Task) string {
	p := projects[t.ProjectID]
	var b strings.Builder
	b.WriteString("# Opportunity #" + itoa(t.ID) + ": " + esc(t.Title) + "\n\n")
	b.WriteString(esc(t.Description) + "\n\n")
	b.WriteString("- Project: " + link(p.Name, "p/"+itoa(p.ID)) + "\n")
	b.WriteString("- Category: " + t.Category + "\n")
	b.WriteString("- Status: " + statusLabel(t) + "\n")
	b.WriteString("- How to take it: " + t.Mode + "\n")
	if len(t.Skills) > 0 {
		b.WriteString("- Skills: " + strings.Join(t.Skills, ", ") + "\n")
	}
	if t.Reward != "" {
		b.WriteString("- Reward: " + esc(t.Reward) + "\n")
	}
	if t.Deadline > 0 {
		b.WriteString("- Deadline: " + date(t.Deadline) + "\n")
	}
	b.WriteString("- Published: " + date(t.CreatedAt) + "\n")
	if t.Contributor != "" {
		b.WriteString("- Contributor: " + userLink(t.Contributor) + "\n")
	}
	if t.Contribution >= 0 {
		b.WriteString("- Verified record: " + link("contribution #"+itoa(t.Contribution), "c/"+itoa(t.Contribution)) + "\n")
	}
	if t.Requirements != "" {
		b.WriteString("\n## Requirements and acceptance criteria\n\n" + esc(t.Requirements) + "\n")
	}
	if len(t.Submissions) > 0 {
		b.WriteString("\n## Submissions\n\n")
		for i, s := range t.Submissions {
			b.WriteString("### Submission " + itoa(i+1) + " by " + userLink(s.Contributor) + ", " + date(s.CreatedAt) + "\n\n")
			for _, e := range s.Evidence {
				b.WriteString("- " + e.Kind + ": " + esc(e.URL) + "\n")
			}
			if s.Decision != "" {
				b.WriteString("\nDecision: **" + decisionLabel(s.Decision) + "** by " + userLink(s.Reviewer) + ", " + date(s.ReviewedAt) + "\n")
				if s.Feedback != "" {
					b.WriteString("\n> " + esc(s.Feedback) + "\n")
				}
			}
			b.WriteString("\n")
		}
	}
	return b.String()
}

func decisionLabel(d string) string {
	switch d {
	case "approve":
		return "approved"
	case "revise":
		return "revision requested"
	case "reject":
		return "rejected"
	}
	return "pending"
}

func renderContribution(c *Contribution) string {
	var b strings.Builder
	b.WriteString("# Verified contribution #" + itoa(c.ID) + "\n\n")
	b.WriteString("**" + esc(c.Title) + "**\n\n")
	b.WriteString("- Contributor: " + userLink(c.Contributor) + "\n")
	b.WriteString("- Project: " + link(projects[c.ProjectID].Name, "p/"+itoa(c.ProjectID)) + "\n")
	b.WriteString("- Opportunity: " + link("#"+itoa(c.TaskID), "t/"+itoa(c.TaskID)) + "\n")
	b.WriteString("- Category: " + c.Category + "\n")
	if len(c.Skills) > 0 {
		b.WriteString("- Skills: " + strings.Join(c.Skills, ", ") + "\n")
	}
	b.WriteString("- Approved by: " + userLink(c.ApprovedBy) + "\n")
	b.WriteString("- Verified: " + date(c.CreatedAt) + "\n\n## Evidence\n\n")
	for _, e := range c.Evidence {
		b.WriteString("- " + e.Kind + ": " + esc(e.URL) + "\n")
	}
	if c.Feedback != "" {
		b.WriteString("\n## Reviewer feedback\n\n> " + esc(c.Feedback) + "\n")
	}
	return b.String()
}

func renderProfile(addr address) string {
	pr, ok := getProfile(addr)
	var b strings.Builder
	if !ok {
		return "# Contributor " + addr.String() + "\n\nNo activity yet.\n"
	}
	title := addr.String()
	if pr.Handle != "" {
		title = esc(pr.Handle)
	}
	b.WriteString("# " + title + "\n\n")
	if pr.Headline != "" {
		b.WriteString(esc(pr.Headline) + "\n\n")
	}
	b.WriteString("- Address: " + addr.String() + "\n")
	b.WriteString("- Verified contributions: " + itoa(len(pr.Contributions)) + "\n")
	b.WriteString("- Projects contributed to: " + itoa(len(pr.Projects)) + "\n")
	b.WriteString("- Submissions: " + itoa(pr.Submissions) + "\n\n")
	if len(pr.Categories) > 0 {
		b.WriteString("## Verified by category\n\n")
		for _, c := range pr.Categories {
			b.WriteString("- " + c.Name + " (" + itoa(c.Count) + ")\n")
		}
		b.WriteString("\n")
	}
	if len(pr.ProvenSkills) > 0 {
		b.WriteString("## Proven skills\n\n")
		for _, s := range pr.ProvenSkills {
			b.WriteString("- " + s.Name + " (" + itoa(s.Count) + ")\n")
		}
		b.WriteString("\n")
	}
	if len(pr.Skills) > 0 {
		b.WriteString("Self-declared skills: " + strings.Join(pr.Skills, ", ") + "\n\n")
	}
	b.WriteString("## Verified work\n\n")
	if len(pr.Contributions) == 0 {
		b.WriteString("None yet.\n")
	}
	for _, id := range pr.Contributions {
		c := contributions[id]
		b.WriteString("- " + link(c.Title, "c/"+itoa(id)) + " for " + esc(projects[c.ProjectID].Name) + " (" + c.Category + "), " + date(c.CreatedAt) + "\n")
	}
	return b.String()
}

func date(unix int64) string {
	if unix == 0 {
		return "-"
	}
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}

// esc keeps user text from breaking the page's markdown structure.
func esc(s string) string {
	r := strings.NewReplacer("\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;", "*", "\\*", "_", "\\_", "`", "\\`", "#", "\\#")
	return r.Replace(s)
}
