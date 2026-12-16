package wanderhat

import (
	"strconv"
	"strings"

	"gno.land/p/g1lqmhwlz3hagn5rdqr8wz2umlqtg4n42r8sasn6/gnomeart/v0"
)

const (
	gardenCols    = 8
	gardenPerPage = 48
	siteURL       = "https://wanderhat.vercel.app"
)

// Render draws Wanderhat as markdown for gnoweb.
//
//	""               home
//	gnome/<addr>     one gnome
//	garden?page=N    every gnome
//	stops            the stop list
//	crawls           public crawls
//	crawl/<id>       one crawl
//	item/<key>       one item
//	stats            numbers and rarity counts
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch {
	case route == "":
		return renderHome()
	case strings.HasPrefix(route, "gnome/"):
		return renderGnome(route[len("gnome/"):])
	case route == "garden":
		return renderGarden(pageParam(query))
	case route == "stops":
		return renderStops()
	case route == "crawls":
		return renderCrawls()
	case strings.HasPrefix(route, "crawl/"):
		return renderCrawl(route[len("crawl/"):])
	case strings.HasPrefix(route, "item/"):
		return renderItem(route[len("item/"):])
	case route == "stats":
		return renderStats()
	}
	return "# Not found\n\n[Back to the Hearth](" + webPath + ")\n"
}

func link(label, sub string) string { return "[" + label + "](" + webPath + ":" + sub + ")" }

func callLink(label, fn string) string {
	return "[" + label + "](" + webPath + "$help&func=" + fn + ")"
}

func nav() string {
	return link("Hearth", "") + " · " + link("Garden", "garden") + " · " + link("Stops", "stops") + " · " +
		link("Crawls", "crawls") + " · " + link("Stats", "stats") + " · [Play on the website](" + siteURL + ")\n\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Wanderhat\n\n")
	b.WriteString(nav())
	b.WriteString("Every player gets a gnome. Your gnome wanders through real Gno.land apps. ")
	b.WriteString("At each stop a checker realm reads that app's own on-chain records, and if you really used it, ")
	b.WriteString("your gnome gets that app's item. Your gnome's look and rarity are rolled from sha256 at its first stop.\n\n")
	b.WriteString("**" + itoa(nGnomes) + "** gnomes · **" + itoa(nHatched) + "** hatched · **" + itoa(nStamps) + "** stamps · **" +
		itoa(len(stopList)) + "** stops\n\n")
	b.WriteString("## Start\n\n")
	b.WriteString("1. " + callLink("Get your gnome", "Join") + " (free, one per wallet)\n")
	b.WriteString("2. Use any app on the " + link("stop list", "stops") + ", then call its checker's `Visit`\n")
	b.WriteString("3. Find your gnome at `" + webPath + ":gnome/<your address>`\n\n")
	if len(recent) > 0 {
		b.WriteString("## Lately at the Hearth\n\n")
		for i := len(recent) - 1; i >= 0; i-- {
			b.WriteString("- " + recent[i] + "\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("## Newest gnomes\n\n")
	b.WriteString(gardenImage(maxInt(1, nGnomes-gardenCols+1), nGnomes, gardenCols))
	b.WriteString("\n\n" + link("See the whole garden", "garden") + "\n")
	return b.String()
}

func renderGnome(addr string) string {
	g := getGnome(addr)
	if g == nil {
		return "# No gnome yet\n\n" + nav() + "`" + cleanText(addr, 60) + "` has no gnome. " + callLink("Get one", "Join") + ".\n"
	}
	var b strings.Builder
	lvl := gnomeart.LevelFor(len(g.Stamps))
	if !g.Hatched {
		b.WriteString("# An unhatched gnome\n\n" + nav())
		b.WriteString(gnomeart.Image("unhatched gnome", gnomeart.Mystery()) + "\n\n")
		b.WriteString("Owner `" + g.Addr + "`. It hatches at its first verified stop. Pick one from the " + link("stop list", "stops") + ".\n")
		return b.String()
	}
	t := traitsOf(g)
	title := gnomeart.TierName(t.Tier) + " gnome"
	if g.Founder {
		title = "Founder " + title
	}
	b.WriteString("# " + title + "\n\n" + nav())
	b.WriteString(gnomeart.Image(title, gnomeart.Gnome(t, g.Items, lvl, g.Founder)) + "\n\n")
	b.WriteString("Owner `" + g.Addr + "` · **" + gnomeart.LevelName(lvl) + "** (level " + itoa(lvl) + ") · " +
		itoa(len(g.Stamps)) + " stamps · hatched at " + stopName(g.HatchStop) + ", block " + itoa64(g.HatchHeight) + "\n\n")
	b.WriteString("## Traits\n\n")
	for _, d := range gnomeart.Describe(t) {
		b.WriteString("- " + d + "\n")
	}
	b.WriteString("\nRarity score " + itoa(t.Score) + ". Seed `" + g.Seed + "`\n\n")
	b.WriteString("## Stamps\n\n")
	if len(g.Stamps) == 0 {
		b.WriteString("None yet.\n")
	}
	for _, k := range g.Stamps {
		st := getStop(k)
		if st == nil {
			continue
		}
		c := claimAt(g.Addr, k)
		line := "- **" + st.Name + "**: " + link(gnomeart.ItemName(st.Item), "item/"+st.Item) + " · block " + itoa64(c.Height)
		if c.Evidence != "" {
			line += " · " + c.Evidence
		}
		b.WriteString(line + "\n")
	}
	if len(g.Crawls) > 0 {
		b.WriteString("\n## Crawls\n\n")
		for _, id := range g.Crawls {
			c := getCrawl(id)
			if c == nil || c.Hidden {
				continue
			}
			mark := "on the way"
			if finished.Has(id + "/" + g.Addr) {
				mark = "finished"
			}
			b.WriteString("- " + link(c.Title, "crawl/"+id) + " · " + mark + "\n")
		}
	}
	if amt := ClaimableOf(g.Addr); amt > 0 {
		b.WriteString("\n**" + gnot(amt) + " GNOT** waiting. " + callLink("Claim it", "ClaimReward") + "\n")
	}
	return b.String()
}

func renderGarden(page int) string {
	var b strings.Builder
	b.WriteString("# The Garden\n\n" + nav())
	if nGnomes == 0 {
		b.WriteString("No gnomes yet. " + callLink("Be the first", "Join") + ".\n")
		return b.String()
	}
	pages := (nGnomes + gardenPerPage - 1) / gardenPerPage
	if page < 1 {
		page = 1
	}
	if page > pages {
		page = pages
	}
	from := (page-1)*gardenPerPage + 1
	to := minInt(nGnomes, from+gardenPerPage-1)
	b.WriteString(gardenImage(from, to, gardenCols) + "\n\n")
	b.WriteString("Gnomes " + itoa(from) + " to " + itoa(to) + " of " + itoa(nGnomes) + ". Eggs have not hatched yet.\n\n")
	if page > 1 {
		b.WriteString(link("Previous", "garden?page="+itoa(page-1)) + " ")
	}
	if page < pages {
		b.WriteString(link("Next", "garden?page="+itoa(page+1)))
	}
	b.WriteString("\n\n")
	for i := from; i <= to; i++ {
		addr := joinSeq.Get(pad(i))
		if addr == nil {
			continue
		}
		a := addr.(string)
		g := getGnome(a)
		label := "egg"
		if g.Hatched {
			label = gnomeart.TierName(traitsOf(g).Tier)
		}
		b.WriteString(itoa(i) + ". " + link(short(a), "gnome/"+a) + " · " + label + " · " + itoa(len(g.Stamps)) + " stamps\n")
	}
	return b.String()
}

// gardenImage draws gnomes numbered from..to (1-based join order).
func gardenImage(from, to, cols int) string {
	var cells []gnomeart.Cell
	for i := from; i <= to; i++ {
		v := joinSeq.Get(pad(i))
		if v == nil {
			continue
		}
		g := getGnome(v.(string))
		c := gnomeart.Cell{Hatched: g.Hatched, Founder: g.Founder}
		if g.Hatched {
			c.Traits = traitsOf(g)
		}
		cells = append(cells, c)
	}
	if len(cells) == 0 {
		return ""
	}
	return gnomeart.Image("garden of gnomes", gnomeart.Garden(cells, minInt(cols, len(cells))))
}

func renderStops() string {
	var b strings.Builder
	b.WriteString("# Stops\n\n" + nav())
	b.WriteString("Each stop is a real Gno.land app. Use the app, then call the checker's `Visit`. ")
	b.WriteString("The checker reads the app's own records; nobody can stamp you by hand.\n\n")
	b.WriteString("| Stop | Item | How to earn it | Stamps |\n|---|---|---|---|\n")
	n := 0
	for _, k := range stopList {
		st := getStop(k)
		if !st.Active {
			continue
		}
		n++
		b.WriteString("| [" + st.Name + "](" + strings.TrimPrefix(st.App, "gno.land") + ") | " +
			link(gnomeart.ItemName(st.Item), "item/"+st.Item) + " | " + st.How + " · " +
			"[Visit](" + strings.TrimPrefix(st.Checker, "gno.land") + "$help&func=Visit) | " + itoa(st.Claims) + " |\n")
	}
	if n == 0 {
		b.WriteString("| No stops open yet | | | |\n")
	}
	var pending []string
	for _, k := range stopList {
		if st := getStop(k); !st.Approved {
			pending = append(pending, st.Name+" (`"+st.Key+"`)")
		}
	}
	if len(pending) > 0 {
		b.WriteString("\n**Waiting for a curator:** " + strings.Join(pending, ", ") + "\n")
	}
	b.WriteString("\nBuilt an app? " + callLink("Propose a stop", "ProposeStop") + ".\n")
	return b.String()
}

func renderCrawls() string {
	var b strings.Builder
	b.WriteString("# Crawls\n\n" + nav())
	b.WriteString("A crawl is a route of stops. Finish every stop to complete it. Some crawls pay a GNOT reward.\n\n")
	shown := 0
	for i := len(crawlOrder) - 1; i >= 0 && shown < 30; i-- {
		c := getCrawl(crawlOrder[i])
		if c.Private || c.Hidden {
			continue
		}
		shown++
		line := "- " + link(c.Title, "crawl/"+c.ID) + " · " + itoa(len(c.Stops)) + " stops · " + itoa(len(c.Finishers)) + " finished"
		if c.PerFinish > 0 && c.Pool >= c.PerFinish {
			line += " · **" + gnot(c.PerFinish) + " GNOT** each"
		}
		b.WriteString(line + "\n")
	}
	if shown == 0 {
		b.WriteString("No public crawls yet.\n")
	}
	b.WriteString("\n" + callLink("Create a crawl", "CreateCrawl") + "\n")
	return b.String()
}

func renderCrawl(id string) string {
	c := getCrawl(id)
	if c == nil {
		return "# No such crawl\n\n" + nav()
	}
	if c.Hidden {
		return "# Hidden crawl\n\n" + nav() + "A curator hid this crawl.\n"
	}
	var b strings.Builder
	b.WriteString("# " + c.Title + "\n\n" + nav())
	if c.Private && c.CodeHash != "" {
		b.WriteString("Private crawl: join with the invite link from its owner. ")
	} else if c.Private {
		b.WriteString("Private crawl for " + itoa(len(c.Invitees)) + " invited gnomes. ")
	}
	b.WriteString("Run by `" + c.Owner + "` · " + itoa(c.Joined) + " joined · " + itoa(len(c.Finishers)) + " finished\n\n")
	if c.PerFinish > 0 && c.Pool >= c.PerFinish {
		b.WriteString("**Reward:** " + gnot(c.PerFinish) + " GNOT to each finisher, " + gnot(c.Pool) + " GNOT left in the pool.\n\n")
	}
	b.WriteString("## Route\n\n")
	for i, k := range c.Stops {
		b.WriteString(itoa(i+1) + ". " + stopName(k) + "\n")
	}
	if c.CodeHash != "" {
		b.WriteString("\n[Join with your invite code](" + webPath + "$help&func=JoinCrawlWithCode&id=" + c.ID + ") (the code is the part after `invite=` in your link)\n")
	} else {
		b.WriteString("\n[Join this crawl](" + webPath + "$help&func=JoinCrawl&id=" + c.ID + ")\n")
	}
	if len(c.Finishers) > 0 {
		b.WriteString("\n## Finished\n\n")
		for i, a := range c.Finishers {
			if i >= 50 {
				break
			}
			b.WriteString("- " + link(short(a), "gnome/"+a) + "\n")
		}
	}
	return b.String()
}

func renderItem(key string) string {
	if !gnomeart.HasItem(key) {
		return "# No such item\n\n" + nav()
	}
	var b strings.Builder
	b.WriteString("# " + gnomeart.ItemName(key) + "\n\n" + nav())
	b.WriteString(gnomeart.Image(gnomeart.ItemName(key), gnomeart.ItemIcon(key)) + "\n\n")
	for _, k := range stopList {
		st := getStop(k)
		if st.Item == key && st.Active {
			b.WriteString("Earned at **" + st.Name + "**: " + st.How + ". " + itoa(st.Claims) + " gnomes have it.\n")
		}
	}
	return b.String()
}

func renderStats() string {
	var b strings.Builder
	b.WriteString("# Stats\n\n" + nav())
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Gnomes | " + itoa(nGnomes) + " |\n| Not team wallets | " + itoa(realUsers()) + " |\n| Hatched | " + itoa(nHatched) + " |\n")
	b.WriteString("| Stamps | " + itoa(nStamps) + " |\n| Founders | " + itoa(nFounders) + " of " + itoa(maxFounders) + " |\n")
	b.WriteString("| Crawls | " + itoa(len(crawlOrder)) + " |\n| Stops | " + itoa(len(stopList)) + " |\n\n")
	b.WriteString("## Rarity so far\n\n| Tier | Hatched | Odds |\n|---|---|---|\n")
	odds := []string{"56.5%", "29.7%", "8.2%", "4.3%", "1.25%"}
	for i := 0; i < 5; i++ {
		b.WriteString("| " + gnomeart.TierName(i) + " | " + itoa(tierCount[i]) + " | " + odds[i] + " |\n")
	}
	return b.String()
}

func stopName(k string) string {
	if st := getStop(k); st != nil {
		return st.Name
	}
	return k
}

func claimAt(addr, k string) claim {
	if v := claims.Get(addr + "/" + k); v != nil {
		return v.(claim)
	}
	return claim{}
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(u int64) string {
	whole := strconv.FormatInt(u/1000000, 10)
	frac := u % 1000000
	if frac == 0 {
		return whole
	}
	f := strconv.FormatInt(frac+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(f, "0")
}

func pageParam(query string) int {
	for _, kv := range strings.Split(query, "&") {
		if strings.HasPrefix(kv, "page=") {
			if n, err := strconv.Atoi(kv[5:]); err == nil {
				return n
			}
		}
	}
	return 1
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}
