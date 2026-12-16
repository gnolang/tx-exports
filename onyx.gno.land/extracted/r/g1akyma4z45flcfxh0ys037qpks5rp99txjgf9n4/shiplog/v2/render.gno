package shiplog

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

const (
	homeFeedSize    = 8
	homeBoardSize   = 10
	projectPageSize = 10
	userFeedSize    = 12
	maxScan         = 500 // most projects scanned for the leaderboard
)

// repoURL is the project's source code.
const repoURL = "https://github.com/DannyTrillion/shiplog"

var (
	router   = mux.NewRouter()
	basePath string // e.g. "/r/g1.../shiplog", for links between pages
)

func init(cur realm) {
	basePath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	router.HandleFunc("", renderHome)
	router.HandleFunc("about", renderAbout)
	router.HandleFunc("p/{slug}", renderProject)
	router.HandleFunc("p/{slug}/{n}", renderRelease)
	router.HandleFunc("u/{addr}", renderUser)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write(notFound("Page not found", "This page doesn't exist."))
	})
	registerAPI()
	seedOwnProject(cur)
}

// seedOwnProject makes Shiplog's first project Shiplog itself, owned by the
// deployer, who can post its future releases like any other builder.
func seedOwnProject(cur realm) {
	Register(cur, "shiplog", "Shiplog", "The public changelog for everything built on Gno.land", repoURL, "tools")
	Ship(cur, "shiplog", "v1.0.0", "launch", "Shiplog is live",
		"- Register a project and ship releases with notes, types and commit links\n"+
			"- Public roadmaps that link planned work to the release that shipped it\n"+
			"- Follow projects, react to releases and tip builders in GNOT\n"+
			"- Streaks and achievements for shipping often\n"+
			"- Realms can post their own releases from code", repoURL)
	AddRoadmapItem(cur, "shiplog", "Mainnet launch")
	AddRoadmapItem(cur, "shiplog", "Weekly digest of everything shipped")
	AddRoadmapItem(cur, "shiplog", "GitHub Action that ships on every release tag")
}

// Render shows Shiplog's pages in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

// ---- Home ----

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	now := time.Now()
	var b strings.Builder

	b.WriteString(renderHero([]stat{
		{strconv.Itoa(projects.Size()), "projects"},
		{strconv.Itoa(feed.Size()), "releases shipped"},
		{strconv.Itoa(builders.Size()), "builders"},
		{strconv.Itoa(totalReactions), "reactions"},
	}) + "\n\n")

	b.WriteString("**The public changelog for everything built on Gno.land.** Post an update and it lands here, on your project page and in your followers' feeds. ")
	b.WriteString("Realms can post their own releases from code, marked <gno-icon name=\"shield-check\" /> *realm-verified*.\n\n")
	b.WriteString(button(txlink.Call("Register"), "Register your project", "") + " " +
		button(txlink.Call("Ship"), "Ship a release", "outline") + " " +
		button(basePath+":about", "How it works", "outline") + "\n\n")

	// Leaderboard.
	b.WriteString("## <gno-icon name=\"flame\" /> Shipping streaks\n\n")
	board := leaderboard(now)
	if len(board) == 0 {
		b.WriteString("*No projects yet. Be the first.*\n\n")
	} else {
		b.WriteString("| Rank | Project | Streak | Releases | Followers | Last shipped |\n")
		b.WriteString("|:---:|---|---|:---:|:---:|---|\n")
		for i, pi := range board {
			last := "–"
			if pi.Releases > 0 {
				last = ago(pi.LastShipped, now)
			}
			streak := "–"
			if pi.WeekStreak > 0 {
				streak = "<gno-icon name=\"flame\" /> " + streakText(pi.WeekStreak)
			}
			b.WriteString("| " + rankText(i) + " | **" + projectLink(pi.Slug, pi.Name) + "**" + realmBadge(pi.RealmPath) +
				" | " + streak +
				" | " + strconv.Itoa(pi.Releases) +
				" | " + strconv.Itoa(pi.Followers) +
				" | " + last + " |\n")
		}
		b.WriteString("\n")
	}

	// Activity.
	b.WriteString("## <gno-icon name=\"chart-bar\" /> Activity\n\n")
	b.WriteString("<gno-frame>\n\n")
	b.WriteString(renderHeatmap(globalDay, now, "Releases per day across all projects") + "\n\n")
	b.WriteString("Every square is a day. The more releases shipped that day, the brighter it glows.\n\n")
	b.WriteString("</gno-frame>\n\n")

	// Latest releases as cards, two per row.
	b.WriteString("## <gno-icon name=\"rocket\" /> Latest releases\n\n")
	if feed.Size() == 0 {
		b.WriteString("*Nothing shipped yet.*\n\n")
	}
	var cards []string
	feed.ReverseIterateByOffset(0, homeFeedSize, func(_ string, v any) bool {
		e := v.(feedEntry)
		p := mustProject(e.slug)
		cards = append(cards, releaseCard(p, p.release(e.n), now, cardOpts{showProject: true}))
		return false
	})
	b.WriteString(grid(cards, 2))

	// Register form.
	b.WriteString("## <gno-icon name=\"plus-circle\" /> Start your shiplog\n\n")
	b.WriteString("Give your project a home on Gno.land. Pick a short slug for its URL; you can change everything else later.\n\n")
	b.WriteString("<gno-form exec=\"Register\">\n")
	b.WriteString("<gno-input name=\"slug\" placeholder=\"my-project (a-z, 0-9 and -)\" description=\"Slug\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"name\" placeholder=\"My Project\" description=\"Name\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"tagline\" placeholder=\"What it does, in one line\" description=\"Tagline\" />\n")
	b.WriteString("<gno-input name=\"link\" placeholder=\"https://github.com/you/project\" description=\"Link\" />\n")
	b.WriteString("<gno-input name=\"category\" placeholder=\"" + strings.Join(categories, " | ") + "\" description=\"Category\" />\n")
	b.WriteString("</gno-form>\n")

	res.Write(b.String())
}

// ---- Project ----

func renderProject(res *mux.ResponseWriter, req *mux.Request) {
	p, ok := projects.Get(req.GetVar("slug")).(*Project)
	if !ok {
		res.Write(notFound("Project not found", "No project has this slug yet. It's free to register."))
		return
	}
	now := time.Now()
	var b strings.Builder

	b.WriteString("[← All projects](" + basePath + ")\n\n")
	b.WriteString("# " + sanitize.InlineText(p.Name) + "\n\n")
	if p.Tagline != "" {
		b.WriteString("*" + sanitize.InlineText(p.Tagline) + "*\n\n")
	}

	// Badges.
	streak := p.weekStreak(now)
	var badges []string
	if streak > 0 {
		badges = append(badges, "<gno-icon name=\"flame\" /> **"+streakText(streak)+" streak**")
	}
	if n := p.releases.Size(); n > 0 && now.Sub(p.release(n).At) < 30*24*time.Hour {
		badges = append(badges, "<gno-icon name=\"rocket\" /> **Shipped this month**")
	}
	if p.RealmPath != "" {
		badges = append(badges, "<gno-icon name=\"shield-check\" /> **Realm-verified**")
	}
	if len(badges) > 0 {
		b.WriteString(strings.Join(badges, " &nbsp;·&nbsp; ") + "\n\n")
	}

	b.WriteString(renderStats([]stat{
		{strconv.Itoa(p.releases.Size()), "releases"},
		{strconv.Itoa(p.followers), "followers"},
		{strconv.Itoa(p.reactions), "reactions"},
		{gnotText(p.tips), "tipped"},
		{strconv.Itoa(streak) + "w", "weekly streak"},
	}) + "\n\n")

	actions := button(txlink.Call("Follow", "slug", p.Slug), "Follow", "") + " " +
		button(txlink.Call("Unfollow", "slug", p.Slug), "Unfollow", "outline")
	if link := sanitize.URL(p.Link); link != "" {
		actions += " " + button(link, "Visit project", "outline")
	}
	b.WriteString(actions + "\n\n")

	// Details and activity side by side.
	b.WriteString("<gno-columns>\n<gno-frame>\n\n")
	b.WriteString("<gno-icon name=\"user\" /> **Owner** &nbsp;" + ownerText(p) + "\n\n")
	if p.maintainers.Size() > 0 {
		var ms []string
		p.maintainers.Iterate("", "", func(k string, _ any) bool {
			ms = append(ms, userLink(address(k)))
			return false
		})
		b.WriteString("<gno-icon name=\"users\" /> **Maintainers** &nbsp;" + strings.Join(ms, ", ") + "\n\n")
	}
	b.WriteString("<gno-icon name=\"calendar\" /> **Since** &nbsp;" + p.Created.UTC().Format("Jan 2, 2006") + "\n\n")
	b.WriteString("<gno-icon name=\"tag\" /> **Latest** &nbsp;" + latestText(p) + "\n\n")
	b.WriteString("</gno-frame>\n<gno-columns-sep>\n<gno-frame>\n\n")
	b.WriteString(renderHeatmap(p.days, now, "Releases per day for "+p.Slug) + "\n\n")
	b.WriteString("</gno-frame>\n</gno-columns>\n\n")

	// Releases, newest first, paginated.
	total := p.releases.Size()
	page := 1
	if v, err := strconv.Atoi(req.Query.Get("page")); err == nil && v > 1 {
		page = v
	}
	pages := (total + projectPageSize - 1) / projectPageSize
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		page = pages
	}

	b.WriteString(renderRoadmap(p))
	b.WriteString("## <gno-icon name=\"tag-milestone\" /> Releases\n\n")
	if total == 0 {
		b.WriteString("*Nothing shipped yet.*\n\n")
	}
	p.releases.ReverseIterateByOffset((page-1)*projectPageSize, projectPageSize, func(_ string, v any) bool {
		b.WriteString(releaseCard(p, v.(*Release), now, cardOpts{notes: true, heading: true}))
		return false
	})
	if pages > 1 {
		var nav []string
		if page > 1 {
			nav = append(nav, button(basePath+":p/"+p.Slug+"?page="+strconv.Itoa(page-1), "Newer", "outline"))
		}
		nav = append(nav, "Page "+strconv.Itoa(page)+" of "+strconv.Itoa(pages))
		if page < pages {
			nav = append(nav, button(basePath+":p/"+p.Slug+"?page="+strconv.Itoa(page+1), "Older", "outline"))
		}
		b.WriteString(strings.Join(nav, " ") + "\n\n")
	}

	// Ship form.
	b.WriteString("## <gno-icon name=\"send\" /> Ship a release\n\n")
	b.WriteString("For the owner and maintainers of this project. Notes support markdown: lists, **bold**, `code` and links.\n\n")
	b.WriteString("<gno-form exec=\"Ship\">\n")
	b.WriteString("<gno-input name=\"slug\" value=\"" + p.Slug + "\" readonly=\"true\" description=\"Project\" />\n")
	b.WriteString("<gno-input name=\"version\" placeholder=\"v1.2.0\" description=\"Version\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"kind\" placeholder=\"" + strings.Join(kinds, " | ") + "\" description=\"Type\" />\n")
	b.WriteString("<gno-input name=\"title\" placeholder=\"What's new, in one line\" description=\"Title\" required=\"true\" />\n")
	b.WriteString("<gno-textarea name=\"notes\" placeholder=\"- Added ... / - Fixed ...\" rows=\"6\" />\n")
	b.WriteString("<gno-input name=\"link\" placeholder=\"https://github.com/you/project/commit/...\" description=\"Commit or changelog link\" />\n")
	b.WriteString("</gno-form>\n")

	res.Write(b.String())
}

// ---- Release ----

func renderRelease(res *mux.ResponseWriter, req *mux.Request) {
	p, ok := projects.Get(req.GetVar("slug")).(*Project)
	if !ok {
		res.Write(notFound("Project not found", "No project has this slug yet."))
		return
	}
	n, err := strconv.Atoi(req.GetVar("n"))
	r := p.release(n)
	if err != nil || r == nil {
		res.Write(notFound("Release not found", "[Back to "+sanitize.InlineText(p.Name)+"]("+basePath+":p/"+p.Slug+")"))
		return
	}
	now := time.Now()
	var b strings.Builder
	b.WriteString("[← " + sanitize.InlineText(p.Name) + "](" + basePath + ":p/" + p.Slug + ")\n\n")
	b.WriteString("# " + sanitize.InlineText(r.Title) + "\n\n")
	b.WriteString(sanitize.InlineCode(r.Version) + " &nbsp;·&nbsp; " + projectLink(p.Slug, p.Name) + realmBadge(r.RealmPath) + "\n\n")
	b.WriteString(releaseCard(p, r, now, cardOpts{notes: true}))
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Shipped | " + r.At.UTC().Format("2006-01-02 15:04 UTC") + " |\n")
	b.WriteString("| Block | " + strconv.FormatInt(r.Height, 10) + " |\n")
	b.WriteString("| Release | #" + strconv.Itoa(r.N) + " of " + strconv.Itoa(p.releases.Size()) + " |\n")
	b.WriteString("| Posted by | " + authorText(r) + " |\n")
	b.WriteString("| Reactions | " + strconv.Itoa(r.TotalReactions()) + " |\n")
	b.WriteString("| Tips | " + gnotText(r.Tips) + " |\n\n")
	res.Write(b.String())
}

// ---- Builder ----

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("addr"))
	if !addr.IsValid() {
		res.Write(notFound("Invalid address", "This isn't a valid Gno.land address."))
		return
	}
	now := time.Now()
	prefix := addr.String() + "/"

	var owned, followed []*Project
	byOwner.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		owned = append(owned, mustProject(strings.TrimPrefix(k, prefix)))
		return false
	})
	follows.Iterate(prefix, prefix+"~", func(k string, _ any) bool {
		followed = append(followed, mustProject(strings.TrimPrefix(k, prefix)))
		return false
	})

	var b strings.Builder
	b.WriteString("[← Shiplog](" + basePath + ")\n\n")
	b.WriteString("# Builder " + shortAddr(addr) + "\n\n")
	b.WriteString("`" + addr.String() + "`\n\n")
	bu, _ := GetBuilder(addr)
	b.WriteString(renderStats([]stat{
		{strconv.Itoa(len(owned)), "projects"},
		{strconv.Itoa(bu.Shipped), "releases shipped"},
		{strconv.Itoa(bu.Reactions), "reactions"},
		{gnotText(bu.Received), "tips received"},
	}) + "\n\n")

	b.WriteString("## <gno-icon name=\"star\" /> Achievements\n\n")
	got := AchievementsOf(addr)
	if len(got) == 0 {
		b.WriteString("*None yet. Ship a release to earn the first one.*\n\n")
	} else {
		b.WriteString("| | Achievement | |\n|---|---|---|\n")
		for _, a := range got {
			b.WriteString("| " + a.Emoji + " | **" + a.Name + "** | " + a.Desc + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## <gno-icon name=\"boxes\" /> Projects\n\n")
	if len(owned) == 0 {
		b.WriteString("*No projects yet.* " + button(basePath, "Start a shiplog", "outline") + "\n\n")
	}
	var cards []string
	for _, p := range owned {
		cards = append(cards, projectCard(p, now))
	}
	b.WriteString(grid(cards, 2))

	b.WriteString("## <gno-icon name=\"star\" /> Following (" + strconv.Itoa(len(followed)) + ")\n\n")
	if len(followed) == 0 {
		b.WriteString("*Not following anything yet. Open a project and press **Follow** to see its releases here.*\n")
		res.Write(b.String())
		return
	}
	var names []string
	for _, p := range followed {
		names = append(names, projectLink(p.Slug, p.Name))
	}
	b.WriteString(strings.Join(names, " · ") + "\n\n")

	// Take the newest few releases of each followed project, then merge.
	var items byNewest
	for _, p := range followed {
		p.releases.ReverseIterateByOffset(0, 5, func(_ string, v any) bool {
			items = append(items, feedItem{p, v.(*Release)})
			return false
		})
	}
	sort.Sort(items)
	if len(items) > userFeedSize {
		items = items[:userFeedSize]
	}
	b.WriteString("### Your feed\n\n")
	if len(items) == 0 {
		b.WriteString("*The projects you follow haven't shipped yet.*\n")
	}
	cards = cards[:0]
	for _, it := range items {
		cards = append(cards, releaseCard(it.p, it.r, now, cardOpts{showProject: true}))
	}
	b.WriteString(grid(cards, 2))
	res.Write(b.String())
}

// ---- About ----

func renderAbout(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("[← Shiplog](" + basePath + ")\n\n")
	b.WriteString("# How Shiplog works\n\n")
	b.WriteString("Shiplog is a changelog that lives on-chain. Every release is a transaction, so its time, author and contents are public and permanent.\n\n")

	b.WriteString("<gno-columns>\n")
	b.WriteString("<gno-frame>\n\n**<gno-icon name=\"plus-circle\" /> 1. Register**\n\nGive your project a slug, a name, a tagline and a link.\n\n</gno-frame>\n<gno-columns-sep>\n")
	b.WriteString("<gno-frame>\n\n**<gno-icon name=\"send\" /> 2. Ship**\n\nPost a release each time you push an update: version, title and markdown notes.\n\n</gno-frame>\n<gno-columns-sep>\n")
	b.WriteString("<gno-frame>\n\n**<gno-icon name=\"star\" /> 3. Grow**\n\nPeople follow, react and tip in GNOT. Ship weekly to keep your streak and earn achievements.\n\n</gno-frame>\n")
	b.WriteString("</gno-columns>\n\n")
	b.WriteString(button(txlink.Call("Register"), "Register a project", "") + " " +
		button(txlink.Call("Ship"), "Ship a release", "outline") + " " +
		button(txlink.Call("AddMaintainer"), "Add a maintainer", "outline") + "\n\n")

	b.WriteString("## <gno-icon name=\"shield-check\" /> Ship from code\n\n")
	b.WriteString("Realms can use Shiplog directly. A project registered by a realm belongs to that realm: only its code can post to it, ")
	b.WriteString("and every post is marked realm-verified. One line in `init()` and every deployment announces itself.\n\n")
	b.WriteString("```go\n")
	b.WriteString("import \"gno.land" + basePath + "\"\n\n")
	b.WriteString("func init(cur realm) {\n")
	b.WriteString("\tshiplog.Register(cross(cur), \"my-app\", \"My App\", \"What it does\", \"https://github.com/me/my-app\", \"tools\")\n")
	b.WriteString("\tshiplog.Ship(cross(cur), \"my-app\", \"v1.0.0\", \"launch\", \"Deployed\", \"First version is live.\", \"\")\n")
	b.WriteString("}\n")
	b.WriteString("```\n\n")
	b.WriteString("Other realms can read Shiplog too: `GetProject`, `LatestRelease`, `ShippedBy`, `GetBuilder`, `AchievementsOf`, `IsFollowing` and `HasReacted` return plain copies. Apps can read JSON from `Render(\"api/...\")`: see the README.\n\n")

	b.WriteString("## <gno-icon name=\"flame\" /> Streaks\n\n")
	b.WriteString("Your streak counts the weeks in a row (Monday to Sunday) with at least one release. ")
	b.WriteString("It survives until a full week passes with nothing shipped, so shipping on Monday after a quiet week still counts.\n\n")

	b.WriteString("## <gno-icon name=\"user\" /> Your page\n\n")
	b.WriteString("Your projects and a feed of everything you follow live at `gno.land" + basePath + ":u/<your address>`.\n\n")
	b.WriteString(button(repoURL, "Source code on GitHub", "outline") + "\n")
	res.Write(b.String())
}

// renderRoadmap lists a project's planned and shipped roadmap items.
func renderRoadmap(p *Project) string {
	if p.roadmap.Size() == 0 {
		return ""
	}
	var b strings.Builder
	b.WriteString("## <gno-icon name=\"chart-bar\" /> Roadmap\n\n")
	var open, done []string
	p.roadmap.Iterate("", "", func(_ string, v any) bool {
		it := v.(*RoadmapItem)
		if it.Done {
			line := "- [x] ~~" + sanitize.InlineText(it.Title) + "~~"
			if it.ShippedIn > 0 {
				line += " — shipped in [#" + strconv.Itoa(it.ShippedIn) + "](" + releaseURL(p.Slug, it.ShippedIn) + ")"
			}
			done = append(done, line)
		} else {
			open = append(open, "- [ ] "+sanitize.InlineText(it.Title))
		}
		return false
	})
	for _, l := range append(open, done...) {
		b.WriteString(l + "\n")
	}
	b.WriteString("\n")
	return b.String()
}
