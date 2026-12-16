package tavern

import (
	"strconv"
	"strings"

	"gno.land/p/moul/realmpath/v0"
	"gno.land/p/moul/txlink/v0"

	"gno.land/r/nym-finney001/day100"
	susers "gno.land/r/sys/users"
)

const perPage = 20

// Render serves the guestbook on gno.land:
//
//	""            the newest messages and how to sign
//	"?page=N"     older messages, 20 per page
func Render(path string) string {
	req := realmpath.Parse(path)
	page, err := strconv.Atoi(req.Query.Get("page"))
	if err != nil || page < 1 {
		page = 1
	}
	if req.Path != "" {
		return "# Page not found\n\n[Back to the Tavern](" + homeURL() + ")\n"
	}

	var b strings.Builder
	b.WriteString("# The Day 100 Tavern\n\n")
	b.WriteString("A guestbook only **Day 100 badge holders** can sign. Leave a line for gno.land's first 100 days.\n\n")

	n := Count()
	b.WriteString("**" + strconv.Itoa(n) + " " + plural(n, "signature", "signatures") + "** · " +
		strconv.Itoa(day100.TotalBadges()) + " Day 100 " + plural(day100.TotalBadges(), "badge", "badges") + " claimed\n\n")
	b.WriteString("### [Sign the guestbook](" + signURL() + ")\n\n")
	b.WriteString("No badge yet? [Claim one at the Day 100 realm](" + day100Home() + ") first, then come back. " +
		"The Tavern checks your badge with one call, `day100.BadgeOf`, every time you sign.\n\n")
	b.WriteString("---\n\n")

	entries := Newest((page-1)*perPage, perPage+1)
	more := len(entries) > perPage
	if more {
		entries = entries[:perPage]
	}
	if len(entries) == 0 {
		if page == 1 {
			b.WriteString("*No signatures yet. Be the first.*\n\n")
		} else {
			b.WriteString("*Nothing here.*\n\n")
		}
	}
	for _, e := range entries {
		head := "**Badge #" + strconv.Itoa(e.Serial) + "** · " + displayName(e.Addr) + " · " + dayLabel(day100.DayOf(e.Time))
		if day100.IsFounding(e.Addr) {
			head += " · Founding holder"
		}
		if e.Edited {
			head += " · edited"
		}
		b.WriteString(head + "\n\n")
		if e.Hidden {
			b.WriteString("> *Hidden by the owner.*\n\n")
		} else {
			b.WriteString("> " + escape(e.Message) + "\n\n")
		}
	}

	var nav []string
	if page > 1 {
		nav = append(nav, "[← Newer]("+homeURL()+"?page="+strconv.Itoa(page-1)+")")
	}
	if more {
		nav = append(nav, "[Older →]("+homeURL()+"?page="+strconv.Itoa(page+1)+")")
	}
	if len(nav) > 0 {
		b.WriteString(strings.Join(nav, " · ") + "\n\n")
	}
	b.WriteString("---\n\n*An independent project for the Gnome Tavern hackathon. Built on the Day 100 badge.*\n")
	return b.String()
}

func signURL() string {
	return txlink.Realm(selfPath).NewLink("Sign").AddArgs("message", "").URL()
}

func homeURL() string {
	return strings.TrimPrefix(selfPath, chainDomain)
}

// day100Home is the Day 100 realm next to this one: .../r/<ns>/tavern → .../r/<ns>/day100.
func day100Home() string {
	return strings.TrimSuffix(homeURL(), "tavern") + "day100"
}

func displayName(addr address) string {
	if data := susers.ResolveAddress(addr); data != nil && !data.IsDeleted() {
		return "@" + data.Name()
	}
	s := addr.String()
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// escape stops a message from turning into links, images, headings or
// HTML on the page: every Markdown control character is backslash-escaped.
func escape(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~", r) {
			b.WriteRune('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// dayLabel names the gno.land day a message was signed on.
func dayLabel(day int) string {
	if day < 0 {
		return "Before launch"
	}
	return "Day " + strconv.Itoa(day)
}
