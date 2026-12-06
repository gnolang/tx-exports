package shiplog

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1gjsadfkq8ps5hqv0c6umptvfyglepc6xge92k7/shiplogic"
)

// basePath is the realm's path on gno.land, used for links.
const basePath = "/r/g1gjsadfkq8ps5hqv0c6umptvfyglepc6xge92k7/shiplog"

// sanitizeInline neutralizes user-supplied text (project names,
// check-in notes, URLs) before it is written into markdown output:
// it escapes the characters that could turn plain text into links,
// images or raw HTML, and folds line breaks so one entry can never
// break out of its line or table cell.
func sanitizeInline(s string) string {
	var sb strings.Builder
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			sb.WriteRune(' ')
		case '[', ']', '(', ')', '`':
			sb.WriteRune('\\')
			sb.WriteRune(r)
		case '<':
			sb.WriteString("&lt;")
		case '>':
			sb.WriteString("&gt;")
		case '|':
			sb.WriteString("\\|")
		default:
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

// Render serves the ShipLog pages:
//
//	""          -> home: the shipping leaderboard
//	"p/<id>"    -> one project: stats + full check-in timeline
//	"u/<addr>"  -> one builder: all their projects
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "p/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "p/"))
		if err != nil {
			return "# ShipLog\n\nInvalid project id."
		}
		return renderProject(id)
	case strings.HasPrefix(path, "u/"):
		return renderUser(strings.TrimPrefix(path, "u/"))
	default:
		return "# ShipLog\n\nUnknown page. [Back to the leaderboard](" + basePath + ")"
	}
}

// sortedProjects returns the projects in leaderboard order:
// points desc, then total check-in days desc, then streak desc,
// then project ID asc (earlier registration wins ties).
func sortedProjects() []*Project {
	out := make([]*Project, len(projects))
	copy(out, projects)
	// Insertion sort: project counts are small and this keeps the
	// ordering logic dependency-free and obviously deterministic.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && ranksBefore(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func ranksBefore(a, b *Project) bool {
	if a.Points != b.Points {
		return a.Points > b.Points
	}
	if a.TotalDays != b.TotalDays {
		return a.TotalDays > b.TotalDays
	}
	if a.Streak != b.Streak {
		return a.Streak > b.Streak
	}
	return a.ID < b.ID
}

func renderHome() string {
	today := shiplogic.Today(time.Now())
	var sb strings.Builder
	sb.WriteString("# ShipLog — the builder shipping leaderboard\n\n")
	sb.WriteString("Ship in public: register a project, check in every day, keep the streak alive.\n\n")
	if len(projects) == 0 {
		sb.WriteString("No projects yet. Be the first to register one and start shipping.\n")
		return sb.String()
	}
	sb.WriteString("| # | Project | Builder | Streak | Days | Kudos | Points |\n")
	sb.WriteString("|---|---------|---------|--------|------|-------|--------|\n")
	for i, p := range sortedProjects() {
		streak := shiplogic.LiveStreak(p.LastDay, p.Streak, today)
		sb.WriteString("| " + strconv.Itoa(i+1) +
			" | [" + sanitizeInline(p.Name) + "](" + basePath + ":p/" + strconv.Itoa(p.ID) + ")" +
			" | [" + p.Owner.String() + "](" + basePath + ":u/" + p.Owner.String() + ")" +
			" | " + strconv.FormatInt(streak, 10) +
			" | " + strconv.FormatInt(p.TotalDays, 10) +
			" | " + strconv.Itoa(p.KudosCount) +
			" | " + strconv.FormatInt(p.Points, 10) +
			" |\n")
	}
	return sb.String()
}

func renderProject(id int) string {
	if id < 0 || id >= len(projects) {
		return "# ShipLog\n\nProject not found. [Back to the leaderboard](" + basePath + ")"
	}
	p := projects[id]
	today := shiplogic.Today(time.Now())
	streak := shiplogic.LiveStreak(p.LastDay, p.Streak, today)

	var sb strings.Builder
	sb.WriteString("# " + sanitizeInline(p.Name) + "\n\n")
	if p.RepoURL != "" {
		sb.WriteString("Repo: " + sanitizeInline(p.RepoURL) + "\n\n")
	}
	sb.WriteString("Builder: [" + p.Owner.String() + "](" + basePath + ":u/" + p.Owner.String() + ")\n\n")
	sb.WriteString("- Registered: " + shiplogic.FormatDay(p.CreatedDay) + "\n")
	sb.WriteString("- Current streak: " + strconv.FormatInt(streak, 10) + " day(s)\n")
	sb.WriteString("- Total check-in days: " + strconv.FormatInt(p.TotalDays, 10) + "\n")
	sb.WriteString("- Kudos: " + strconv.Itoa(p.KudosCount) + "\n")
	sb.WriteString("- Points: " + strconv.FormatInt(p.Points, 10) + "\n\n")
	sb.WriteString("## Shipping log\n\n")
	if len(p.Entries) == 0 {
		sb.WriteString("No check-ins yet.\n")
		return sb.String()
	}
	for i := len(p.Entries) - 1; i >= 0; i-- {
		e := p.Entries[i]
		sb.WriteString("- **" + shiplogic.FormatDay(e.Day) + "** — " + sanitizeInline(e.Note) + "\n")
	}
	return sb.String()
}

func renderUser(addr string) string {
	var sb strings.Builder
	sb.WriteString("# Builder " + addr + "\n\n")
	found := false
	for _, p := range projects {
		if p.Owner.String() != addr {
			continue
		}
		found = true
		sb.WriteString("- [" + sanitizeInline(p.Name) + "](" + basePath + ":p/" + strconv.Itoa(p.ID) + ")" +
			" — streak " + strconv.FormatInt(p.Streak, 10) +
			", days " + strconv.FormatInt(p.TotalDays, 10) +
			", kudos " + strconv.Itoa(p.KudosCount) +
			", points " + strconv.FormatInt(p.Points, 10) + "\n")
	}
	if !found {
		sb.WriteString("This builder has not registered any project yet.\n")
	}
	return sb.String()
}
