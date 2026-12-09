package tastingroom

import (
	"strconv"
	"strings"

	"gno.land/p/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/menu"
)

// AppURL is where the Taster web app lives. Linked from the about page.
const AppURL = "https://github.com/bilal-feroz/Taster"

// Render serves three kinds of page:
//
//	""                   index of realms with menus (page 1)
//	"page/<n>"           index page n, PageSize realms per page
//	"realm/<pkgpath>"    one realm's latest menu and version count
//	"about"              what Taster is
func Render(path string) string {
	switch {
	case path == "":
		return renderIndex(1)
	case strings.HasPrefix(path, "page/"):
		n, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || n < 1 {
			return "# Not found\n\nPages are numbered from 1.\n"
		}
		return renderIndex(n)
	case strings.HasPrefix(path, "realm/"):
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	case path == "about":
		return renderAbout()
	}
	return "# Not found\n\nTry the [index](/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom) or [about](/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom:about).\n"
}

func renderIndex(page int) string {
	var b strings.Builder
	b.WriteString("# The Tasting Room\n\n")
	b.WriteString("Realms that declare their effects with a menu. Taster compares every " +
		"transaction against these before you sign. [What is this?](:about)\n\n")

	total := menus.Size()
	if total == 0 {
		b.WriteString("No menus yet. A realm publishes one with `tastingroom.Register`.\n")
		return b.String()
	}
	offset := (page - 1) * PageSize
	if offset >= total {
		return "# Not found\n\nThere are only " + itoa(pages(total)) + " pages.\n"
	}

	b.WriteString("| Realm | Dishes | Versions |\n| --- | --- | --- |\n")
	menus.IterateByOffset(offset, PageSize, func(key string, v any) bool {
		l := v.(*listing)
		dishes := "?"
		if m, err := menu.Parse(l.versions[len(l.versions)-1]); err == nil {
			dishes = itoa(len(m.Dishes))
		}
		b.WriteString("| [" + key + "](:realm/" + key + ") | " + dishes + " | " + itoa(len(l.versions)) + " |\n")
		return false
	})

	b.WriteString("\n" + itoa(total) + " realms · page " + itoa(page) + " of " + itoa(pages(total)))
	if page > 1 {
		b.WriteString(" · [previous](:page/" + itoa(page-1) + ")")
	}
	if page < pages(total) {
		b.WriteString(" · [next](:page/" + itoa(page+1) + ")")
	}
	b.WriteString("\n")
	return b.String()
}

func renderRealm(realm string) string {
	l := get(realm)
	if l == nil {
		return "# " + realm + "\n\nNo menu published. Taster will say so when you taste a call to this realm.\n"
	}
	m, err := menu.Parse(l.versions[len(l.versions)-1])
	if err != nil {
		return "# " + realm + "\n\nThe stored menu no longer parses: " + err.Error() + "\n"
	}
	return "# " + realm + "\n\n" +
		"Menu version `" + m.Version + "` · " + itoa(len(l.versions)) + " kept · " +
		"registered at block " + strconv.FormatInt(l.height, 10) + "\n\n" +
		m.Render() + "\n" +
		"[Source](/" + strings.TrimPrefix(realm, "gno.land/") + "$source) · [All menus](/r/g10pncvp4zfr9098wtqw6jrle8m0etngtthvg97k/tastingroom)\n"
}

func renderAbout() string {
	return "# About Taster\n\n" +
		"Taster tastes every Gno transaction before you sign it. It reads the realm's " +
		"source from the chain, traces the realms it crosses, dry-runs the call on " +
		"Onyx without committing, and compares what would happen with the menu the " +
		"realm declared here.\n\n" +
		"A menu lists, for each function, the most it can take from you and the realms " +
		"it may call. Publish yours with six lines of Gno:\n\n" +
		"```go\n" +
		"var myMenu = menu.New(\"gno.land/r/you/app\", \"1\").\n" +
		"\tDish(\"Pour\").Spends(\"ugnot\", 1000000).Done().Build()\n\n" +
		"func Menu() string { return myMenu.String() }\n\n" +
		"func PublishMenu(cur realm) { tastingroom.Register(cross(cur), Menu()) }\n" +
		"```\n\n" +
		"[Taster on GitHub](" + AppURL + ")\n"
}

func pages(total int) int {
	return (total + PageSize - 1) / PageSize
}

// deployed by gno/scripts/deploy.sh at 2026-12-09T13:41:45Z
