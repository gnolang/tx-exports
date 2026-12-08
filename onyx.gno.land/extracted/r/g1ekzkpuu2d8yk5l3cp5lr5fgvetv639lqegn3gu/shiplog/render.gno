package shiplog

import (
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
)

const (
	// listPageSize is the number of rows on a paged list.
	listPageSize = 10
	// previewSize is the number of milestones and reviews on a project page.
	previewSize = 5
)

// Render returns the markdown page for a gnoweb path:
//
//	""                          home: totals, latest ships, projects
//	"project/{id}"              one project with its latest milestones and reviews
//	"project/{id}/milestones"   every milestone of a project
//	"project/{id}/reviews"      every review of a project
//	"builder/{address}"         the projects one address owns
//
// Paged lists take a "?page=N" query.
func Render(path string) string {
	route, rawQuery, _ := strings.Cut(path, "?")
	route = strings.Trim(route, "/")
	page := pageParam(rawQuery)

	if route == "" {
		return renderHome(page)
	}

	parts := strings.Split(route, "/")
	switch parts[0] {
	case "project":
		if len(parts) < 2 || len(parts) > 3 {
			break
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil {
			break
		}
		ps := getProject(id)
		if ps == nil {
			break
		}
		if len(parts) == 2 {
			return renderProject(ps)
		}
		switch parts[2] {
		case "milestones":
			return renderMilestones(ps, page)
		case "reviews":
			return renderReviews(ps, page)
		}
	case "builder":
		if len(parts) != 2 {
			break
		}
		addr := address(parts[1])
		if !addr.IsValid() {
			break
		}
		return renderBuilder(addr)
	}
	return renderNotFound()
}

func renderNotFound() string {
	return "# Page not found\n\nThere is nothing at this path. " +
		link("Back to ShipLog", realmLink) + "\n"
}

func renderHome(page int) string {
	var b strings.Builder
	nProjects, nMilestones, nReviews, nEndorsements := Stats()

	b.WriteString("# ShipLog\n\n")
	b.WriteString("Ship in public and get reviewed on-chain. Builders register a project, " +
		"log each milestone with a link that proves it, and collect tagged reviews and " +
		"endorsements from their peers. Everything on this page is realm state.\n\n")
	b.WriteString(count(nProjects, "project") + " · " + count(nMilestones, "milestone") + " · " +
		count(nReviews, "review") + " · " + count(nEndorsements, "endorsement") + "\n\n")
	b.WriteString(link("Register a project", txLink("RegisterProject")) + "\n\n")

	offset, page, pages := paginate(nProjects, listPageSize, page)

	if page == 1 && len(recentShips) > 0 {
		b.WriteString("## Latest ships\n\n")
		for i := len(recentShips) - 1; i >= 0; i-- {
			ref := recentShips[i]
			ps := getProject(ref.projectID)
			if ps == nil {
				continue
			}
			m := ps.getMilestone(ref.milestoneID)
			if m == nil {
				continue
			}
			b.WriteString("- **" + sanitize.InlineText(m.Title) + "** in " +
				link(sanitize.InlineText(ps.info.Name), projectLink(ps.info.ID)) +
				" · " + fmtTime(m.Timestamp) + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Projects\n\n")
	if nProjects == 0 {
		b.WriteString("No projects yet. " + link("Register the first one", txLink("RegisterProject")) + ".\n\n")
	} else {
		b.WriteString("| # | Project | Owner | Milestones | Reviews | Endorsements | Last ship |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- | --- |\n")
		projects.ReverseIterateByOffset(offset, listPageSize, func(_ string, v any) bool {
			p := v.(*projectState).info
			b.WriteString("| " + utoa(p.ID) + " | " + projectCell(p) + " | " + addrLink(p.Owner) + " | " +
				itoa(p.MilestoneCount) + " | " + itoa(p.ReviewCount) + " | " +
				itoa(p.EndorsementCount) + " | " + fmtLastShip(p.LastShipAt) + " |\n")
			return false
		})
		b.WriteString("\n")
		writePager(&b, realmLink, page, pages)
	}

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Register** a project with `RegisterProject`: a name, a one-line summary, a repo URL and a demo URL.\n")
	b.WriteString("2. **Ship** with `AddMilestone` each time you deliver something, and attach a link that proves it.\n")
	b.WriteString("3. **Review** any project with `AddReview`, tagged `" + strings.Join(Tags(), "`, `") + "`.\n\n")
	b.WriteString("Other realms can call the same functions, and read a project with `GetProject`, " +
		"`MilestoneCount` or `EndorsementCount`.\n")
	return b.String()
}

func renderProject(ps *projectState) string {
	var b strings.Builder
	p := ps.info
	id := utoa(p.ID)

	b.WriteString("# " + sanitize.InlineText(p.Name) + "\n\n")
	if !p.Active {
		b.WriteString("**Archived.** The owner closed this project: it accepts no new milestones or reviews.\n\n")
	}
	b.WriteString(sanitize.InlineText(p.Summary) + "\n\n")

	b.WriteString("- **Project ID:** " + id + "\n")
	b.WriteString("- **Owner:** " + addrLink(p.Owner) + "\n")
	if ps.maintainers.Size() > 0 {
		var names []string
		ps.maintainers.Iterate("", "", func(key string, _ any) bool {
			names = append(names, addrLink(address(key)))
			return false
		})
		b.WriteString("- **Maintainers:** " + strings.Join(names, ", ") + "\n")
	}
	b.WriteString("- **Repo:** " + urlLink(p.RepoURL) + "\n")
	b.WriteString("- **Demo:** " + urlLink(p.DemoURL) + "\n")
	b.WriteString("- **Registered:** " + fmtTime(p.CreatedAt) + " at block " + strconv.FormatInt(p.Height, 10) + "\n")
	b.WriteString("- **Activity:** " + count(p.MilestoneCount, "milestone") + " · " +
		count(p.ReviewCount, "review") + " · " + count(p.EndorsementCount, "endorsement") + "\n\n")

	if p.Active {
		b.WriteString(link("Add a milestone", txLink("AddMilestone", "projectID", id)) + " · " +
			link("Review this project", txLink("AddReview", "projectID", id, "milestoneID", "0")) + " · " +
			link("Endorse this project", txLink("Endorse", "projectID", id, "milestoneID", "0")) + "\n\n")
	}

	b.WriteString("## Milestones\n\n")
	if p.MilestoneCount == 0 {
		b.WriteString("Nothing shipped yet.\n\n")
	} else {
		ps.milestones.ReverseIterateByOffset(0, previewSize, func(_ string, v any) bool {
			writeMilestone(&b, v.(*Milestone), p.Active)
			return false
		})
		if p.MilestoneCount > previewSize {
			b.WriteString(link("See all "+itoa(p.MilestoneCount)+" milestones", projectLink(p.ID)+"/milestones") + "\n\n")
		}
	}

	b.WriteString("## Reviews\n\n")
	if p.ReviewCount == 0 {
		b.WriteString("No reviews yet.\n\n")
	} else {
		ps.reviews.ReverseIterateByOffset(0, previewSize, func(_ string, v any) bool {
			writeReview(&b, v.(Review))
			return false
		})
		if p.ReviewCount > previewSize {
			b.WriteString(link("See all "+itoa(p.ReviewCount)+" reviews", projectLink(p.ID)+"/reviews") + "\n\n")
		}
	}

	b.WriteString(link("← All projects", realmLink) + "\n")
	return b.String()
}

func renderMilestones(ps *projectState, page int) string {
	var b strings.Builder
	p := ps.info
	offset, page, pages := paginate(p.MilestoneCount, listPageSize, page)

	b.WriteString("# " + sanitize.InlineText(p.Name) + ": milestones\n\n")
	if p.MilestoneCount == 0 {
		b.WriteString("Nothing shipped yet.\n\n")
	}
	ps.milestones.ReverseIterateByOffset(offset, listPageSize, func(_ string, v any) bool {
		writeMilestone(&b, v.(*Milestone), p.Active)
		return false
	})
	writePager(&b, projectLink(p.ID)+"/milestones", page, pages)
	b.WriteString(link("← Back to the project", projectLink(p.ID)) + "\n")
	return b.String()
}

func renderReviews(ps *projectState, page int) string {
	var b strings.Builder
	p := ps.info
	offset, page, pages := paginate(p.ReviewCount, listPageSize, page)

	b.WriteString("# " + sanitize.InlineText(p.Name) + ": reviews\n\n")
	if p.ReviewCount == 0 {
		b.WriteString("No reviews yet.\n\n")
	}
	ps.reviews.ReverseIterateByOffset(offset, listPageSize, func(_ string, v any) bool {
		writeReview(&b, v.(Review))
		return false
	})
	writePager(&b, projectLink(p.ID)+"/reviews", page, pages)
	b.WriteString(link("← Back to the project", projectLink(p.ID)) + "\n")
	return b.String()
}

func renderBuilder(addr address) string {
	var b strings.Builder
	owned := ListProjectsByOwner(addr, 0, MaxPageSize)

	b.WriteString("# Builder " + addr.String() + "\n\n")
	if len(owned) == 0 {
		b.WriteString("This address owns no projects.\n\n")
	} else {
		b.WriteString("| # | Project | Milestones | Reviews | Endorsements | Last ship |\n")
		b.WriteString("| --- | --- | --- | --- | --- | --- |\n")
		for _, p := range owned {
			b.WriteString("| " + utoa(p.ID) + " | " + projectCell(p) + " | " +
				itoa(p.MilestoneCount) + " | " + itoa(p.ReviewCount) + " | " +
				itoa(p.EndorsementCount) + " | " + fmtLastShip(p.LastShipAt) + " |\n")
		}
		b.WriteString("\n")
		if len(owned) == MaxPageSize {
			b.WriteString("Showing the first " + itoa(MaxPageSize) + " projects.\n\n")
		}
	}
	b.WriteString(link("← All projects", realmLink) + "\n")
	return b.String()
}

func writeMilestone(b *strings.Builder, m *Milestone, active bool) {
	pid, mid := utoa(m.ProjectID), utoa(m.ID)

	b.WriteString("### #" + mid + " " + sanitize.InlineText(m.Title) + "\n\n")
	b.WriteString(sanitize.InlineText(m.Summary) + "\n\n")
	b.WriteString("- **Proof:** " + urlLink(m.Link) + "\n")
	b.WriteString("- **Shipped:** " + fmtTime(m.Timestamp) + " at block " + strconv.FormatInt(m.Height, 10) +
		" by " + addrLink(m.Author) + "\n")
	b.WriteString("- **Feedback:** " + count(m.ReviewCount, "review") + " · " +
		count(m.EndorsementCount, "endorsement") + "\n\n")
	if active {
		b.WriteString(link("Review this milestone", txLink("AddReview", "projectID", pid, "milestoneID", mid)) + " · " +
			link("Endorse this milestone", txLink("Endorse", "projectID", pid, "milestoneID", mid)) + "\n\n")
	}
}

func writeReview(b *strings.Builder, r Review) {
	target := "the project"
	if r.MilestoneID != 0 {
		target = "milestone #" + utoa(r.MilestoneID)
	}
	b.WriteString("**" + tagLabel(r.Tag) + "** on " + target + " · " + addrLink(r.Reviewer) +
		" · " + fmtTime(r.Timestamp) + "\n")
	b.WriteString("\n" + quote(r.Comment) + "\n")
}

// quote renders user text as a plain-text blockquote. Each line is escaped on
// its own, so markdown in a comment (links, images, headings, tables, HTML)
// shows up as the characters the reviewer typed. Line breaks are kept.
func quote(text string) string {
	lines := strings.Split(text, "\n")
	for i, line := range lines {
		line = sanitize.InlineText(strings.TrimSpace(line))
		// A line made only of '=' would turn the line above it into a heading.
		if line != "" && strings.Trim(line, "=") == "" {
			line = "\\" + line
		}
		lines[i] = line
	}

	var b strings.Builder
	for i, line := range lines {
		if line == "" {
			b.WriteString(">\n")
			continue
		}
		b.WriteString("> " + line)
		// A trailing backslash is a hard line break, but only when more text
		// follows in the same paragraph.
		if i+1 < len(lines) && lines[i+1] != "" {
			b.WriteString("\\")
		}
		b.WriteString("\n")
	}
	return b.String()
}

// writePager writes the previous/next links of a paged list at base.
func writePager(b *strings.Builder, base string, page, pages int) {
	if pages <= 1 {
		return
	}
	var parts []string
	if page > 1 {
		parts = append(parts, link("← Newer", base+"?page="+itoa(page-1)))
	}
	parts = append(parts, "Page "+itoa(page)+" of "+itoa(pages))
	if page < pages {
		parts = append(parts, link("Older →", base+"?page="+itoa(page+1)))
	}
	b.WriteString(strings.Join(parts, " · ") + "\n\n")
}

// paginate returns the offset of the first row of the requested page, the
// page number clamped to the valid range, and the number of pages.
func paginate(total, size, page int) (offset, clamped, pages int) {
	pages = (total + size - 1) / size
	if pages < 1 {
		pages = 1
	}
	if page < 1 {
		page = 1
	}
	if page > pages {
		page = pages
	}
	return (page - 1) * size, page, pages
}

// pageParam reads the "page" query parameter, defaulting to 1.
func pageParam(rawQuery string) int {
	if rawQuery == "" {
		return 1
	}
	values, err := url.ParseQuery(rawQuery)
	if err != nil {
		return 1
	}
	n, err := strconv.Atoi(values.Get("page"))
	if err != nil || n < 1 {
		return 1
	}
	return n
}

// link builds a markdown link. text must already be safe for inline use.
func link(text, href string) string {
	return "[" + text + "](" + href + ")"
}

func projectLink(id uint64) string {
	return realmLink + ":project/" + utoa(id)
}

// txLink returns the gnoweb help URL that pre-fills a call to fn. args are
// alternating parameter names and values.
func txLink(fn string, args ...string) string {
	out := realmLink + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		out += "&" + args[i] + "=" + url.QueryEscape(args[i+1])
	}
	return out
}

// projectCell is the table cell that names a project.
func projectCell(p Project) string {
	cell := link(sanitize.TableCell(p.Name), projectLink(p.ID))
	if !p.Active {
		cell += " (archived)"
	}
	return cell
}

// addrLink shows a shortened address that links to its builder page.
func addrLink(addr address) string {
	s := addr.String()
	if !addr.IsValid() {
		return sanitize.InlineText(s)
	}
	return link(s[:8]+"…"+s[len(s)-4:], realmLink+":builder/"+s)
}

// urlLink shows a stored URL without its scheme and links to it.
func urlLink(raw string) string {
	text := strings.TrimPrefix(strings.TrimPrefix(raw, "https://"), "http://")
	href := sanitize.URL(raw)
	if href == "" {
		return sanitize.InlineText(text)
	}
	return link(sanitize.InlineText(text), href)
}

func tagLabel(tag string) string {
	switch tag {
	case TagEdgeCase:
		return "Edge case"
	case TagUX:
		return "UX"
	case TagComposability:
		return "Composability"
	case TagEndorse:
		return "Endorsement"
	}
	return sanitize.InlineText(tag)
}

// count formats a number with its noun, such as "1 review" or "3 reviews".
func count(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return itoa(n) + " " + noun + "s"
}

func fmtTime(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

func fmtLastShip(unix int64) string {
	if unix == 0 {
		return "none yet"
	}
	return time.Unix(unix, 0).UTC().Format("2006-01-02")
}
