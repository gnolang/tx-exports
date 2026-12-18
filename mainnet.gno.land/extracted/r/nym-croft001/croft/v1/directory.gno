package croft

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
	"gno.land/r/nym-croft001/guestbook/v1"
	"gno.land/r/nym-croft001/poll/v1"
	"gno.land/r/nym-croft001/rsvp/v1"
	"gno.land/r/nym-croft001/tipjar/v1"
)

const (
	maxDirItems = 30
	maxDirTags  = 30
)

type dirEntry struct {
	page     *Page
	activity int
}

// renderDirectory serves:
//   - "dir"            all visible pages (recently updated first)
//   - "dir/active"     external visible pages ranked by visitor interactions
//   - "dir/tag/<tag>"  visible pages carrying <tag>
//   - "dir/<type>"     visible pages of type personal|project|event|community|campaign
func renderDirectory(sub string) string {
	s := strings.Trim(strings.TrimSpace(sub), "/")
	mode := "recent"
	filterType := ""
	filterTag := ""
	heading := "Croft Directory — Recently Updated"

	switch {
	case s == "":
		// all visible, recently updated
	case s == "active":
		mode = "active"
		heading = "🔥 Croft Directory — Most Active (External)"
	case strings.HasPrefix(s, "tag/"):
		filterTag = strings.ToLower(strings.TrimSpace(strings.TrimPrefix(s, "tag/")))
		if len(filterTag) > 40 {
			filterTag = croftkit.EnforceBudget(filterTag, 40)
		}
		heading = "🏷️ Croft Directory — #" + croftkit.SanitizeInline(filterTag)
	case croftkit.IsValidPageType(s):
		filterType = croftkit.NormalizePageType(s)
		heading = "Croft Directory — " + croftkit.PageTypeLabel(filterType)
	default:
		return "# Directory filter not found\n\nUnknown directory filter " + croftkit.SanitizeCodeSpan(s, 64) + ".\n\n[← Browse Directory](" + relativeRealmPath + ":dir)"
	}

	var b strings.Builder
	b.WriteString("# " + inlineCroftIcon() + " " + heading + "\n\n")
	b.WriteString(renderDirNav(s))
	b.WriteString("\n\n")

	// Bounded top-K selection (M-06): avoids full-slice allocation and O(N^2) sort.
	list := make([]dirEntry, 0, maxDirItems)
	tagCounts := avl.Tree{}

	for _, h := range pageOrder {
		p := getPage(h)
		if p == nil || p.Hidden {
			continue
		}
		for _, t := range p.Tags {
			prev := 0
			if v := tagCounts.Get(t); v != nil {
				prev = v.(int)
			}
			tagCounts.Set(t, prev+1)
		}
		if mode == "active" && isTeam(p.Owner) {
			continue
		}
		if filterType != "" {
			pt := p.Type
			if pt == "" {
				pt = croftkit.DefaultPageType
			}
			if pt != filterType {
				continue
			}
		}
		if filterTag != "" && !pageHasTag(p, filterTag) {
			continue
		}
		act := 0
		if mode == "active" {
			act = pageActivityCount(p)
		}
		cand := dirEntry{page: p, activity: act}
		pos := len(list)
		for i := 0; i < len(list); i++ {
			if dirBefore(cand, list[i], mode) {
				pos = i
				break
			}
		}
		if pos >= maxDirItems {
			continue
		}
		if len(list) < maxDirItems {
			list = append(list, dirEntry{})
		}
		for k := len(list) - 1; k > pos; k-- {
			list[k] = list[k-1]
		}
		list[pos] = cand
	}

	b.WriteString("## Pages\n\n")
	if len(list) == 0 {
		b.WriteString("_No matching visible pages yet._\n\n")
	} else {
		limit := len(list)
		if limit > maxDirItems {
			limit = maxDirItems
		}
		for i := 0; i < limit; i++ {
			e := list[i]
			p := e.page
			act := e.activity
			if mode != "active" {
				act = pageActivityCount(p)
			}
			title := p.Handle
			if p.Title != "" {
				title = croftkit.SanitizeInline(p.Title)
			}
			b.WriteString("- ")
			b.WriteString(croftkit.ThemeIcon(p.Theme))
			b.WriteString(" **[")
			b.WriteString(title)
			b.WriteString("](")
			b.WriteString(relativeRealmPath)
			b.WriteString(":")
			b.WriteString(p.Handle)
			b.WriteString(")** · ")
			b.WriteString(croftkit.PageTypeLabel(p.Type))
			if dn := DisplayNameOf(p.Owner.String()); dn != "" {
				b.WriteString(" · by ")
				b.WriteString(croftkit.SanitizeInline(dn))
			}
			if act > 0 {
				b.WriteString(" · **")
				b.WriteString(strconv.Itoa(act))
				b.WriteString(" actions**")
			}
			for _, tag := range p.Tags {
				b.WriteString(" · [`#")
				b.WriteString(tag)
				b.WriteString("`](")
				b.WriteString(relativeRealmPath)
				b.WriteString(":dir/tag/")
				b.WriteString(tag)
				b.WriteByte(')')
			}
			b.WriteByte('\n')
		}
		b.WriteByte('\n')
	}

	if tagCounts.Size() > 0 {
		b.WriteString("## Tags\n\n")
		shownTags := 0
		tagCounts.Iterate("", "", func(key string, val any) bool {
			if shownTags >= maxDirTags {
				return true
			}
			if shownTags > 0 {
				b.WriteString(" · ")
			}
			shownTags++
			b.WriteString("[`#" + key + "` (" + strconv.Itoa(val.(int)) + ")](" + relativeRealmPath + ":dir/tag/" + key + ")")
			return false
		})
		b.WriteString("\n\n")
	}

	b.WriteString("---\n[← Home](" + relativeRealmPath + ") · [Build yours](" + relativeRealmPath + ":build) · [Widget catalog](" + relativeRealmPath + ":catalog) · [Metrics](" + relativeRealmPath + ":metrics)\n")
	return b.String()
}

func renderDirNav(active string) string {
	var b strings.Builder
	links := []struct {
		slug, label string
	}{
		{"", "All"},
		{"active", "🔥 Most Active"},
		{"community", "🏛️ Communities"},
		{"event", "📅 Events"},
		{"project", "🚀 Projects"},
		{"campaign", "🎯 Campaigns"},
		{"portfolio", "💼 Portfolios"},
	}
	for i, item := range links {
		if i > 0 {
			b.WriteString(" · ")
		}
		target := relativeRealmPath + ":dir"
		if item.slug != "" {
			target += "/" + item.slug
		}
		if active == item.slug {
			b.WriteString("**" + item.label + "**")
		} else {
			b.WriteString("[" + item.label + "](" + target + ")")
		}
	}
	return b.String()
}

func pageActivityCount(p *Page) int {
	return guestbook.EntryCountPage(p.Owner, p.Handle) +
		tipjar.TipCountPage(p.Owner, p.Handle) +
		poll.VoteCount(p.Owner, p.Handle) +
		rsvp.AttendeeCount(p.Owner, p.Handle)
}

func dirBefore(a, b dirEntry, mode string) bool {
	if mode == "active" {
		if a.activity != b.activity {
			return a.activity > b.activity
		}
	}
	if a.page.Updated != b.page.Updated {
		return a.page.Updated > b.page.Updated
	}
	return a.page.Handle < b.page.Handle
}

func pageHasTag(p *Page, tag string) bool {
	for _, t := range p.Tags {
		if t == tag {
			return true
		}
	}
	return false
}
