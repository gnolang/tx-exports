// Package atlas is Realm Atlas: a living 2D map of Gno.land, rendered
// on-chain. Every realm is an island — its coastline, biome and place in
// the world are generated deterministically from its path. Islands grow
// when their realm sends heartbeats, when visitors plant flags, and when
// sailors tip the island's owner.
//
// Sail the world from Render: "" is the whole ocean, "region/X/Y" zooms
// into one sea, "island/ID" lands on an island, "leaderboard" ranks the
// great islands, "search/TERM" charts a course to matching realms.
package atlas

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	atlasgen "gno.land/p/g1yfw3upppgepahra50lkyrtthc95t0rvpwutmd5/atlas/v0"
)

const (
	denom       = "ugnot"
	maxBatch    = 300
	maxEvents   = 60
	maxNameLen  = 64
	realmPrefix = "gno.land/r/"
)

type Island struct {
	Path       string
	Name       string
	Activity   int64 // heartbeats
	Flags      int64
	Tips       int64 // ugnot tipped to owner
	TipCount   int64
	Visits     int64
	Registered int64 // block height
}

var chartedBy = address("g1yfw3upppgepahra50lkyrtthc95t0rvpwutmd5")

var (
	islands []Island
	index   = map[string]int{}
	events  []string
	// regionCounts[ry][rx], maintained on register for the ocean view.
	regionCounts [atlasgen.RegionsY][atlasgen.RegionsX]int64
	totalTips    int64
	totalFlags   int64
)

func caller(cur realm) address { return cur.Previous().Address() }

func logEvent(s string) {
	events = append(events, s)
	if len(events) > maxEvents {
		events = events[len(events)-maxEvents:]
	}
}

func clean(s string, max int) string {
	s = strings.TrimSpace(s)
	for _, r := range []string{"|", "#", "`", "[", "]", "(", ")", "<", ">", "\n", "\r", "\""} {
		s = strings.ReplaceAll(s, r, "")
	}
	if len(s) > max {
		s = s[:max]
	}
	return s
}

func validPath(p string) bool {
	if !strings.HasPrefix(p, realmPrefix) || len(p) > 160 {
		return false
	}
	for i := 0; i < len(p); i++ {
		c := p[i]
		ok := c >= 'a' && c <= 'z' || c >= '0' && c <= '9' ||
			c == '/' || c == '-' || c == '_' || c == '.'
		if !ok {
			return false
		}
	}
	return len(strings.Split(p, "/")) >= 4
}

func register(p, name string) (int, bool) {
	if id, ok := index[p]; ok {
		return id, false
	}
	if name == "" {
		name = atlasgen.Name(p)
	}
	id := len(islands)
	islands = append(islands, Island{
		Path: p, Name: clean(name, maxNameLen),
	})
	index[p] = id
	rx, ry := atlasgen.Region(p)
	regionCounts[ry][rx]++
	return id, true
}

// Register charts one realm as an island. Anyone may chart any realm;
// charting an already-charted realm returns its existing island id.
func Register(cur realm, path, name string) int {
	if !validPath(path) {
		panic("path must look like gno.land/r/<namespace>/<name>")
	}
	id, fresh := register(path, name)
	if fresh {
		logEvent("New island charted: " + islands[id].Name + " (" + path + ")")
	}
	return id
}

// RegisterBatch charts many realms at once from a newline-separated list.
// Restricted to the chart keeper so the map cannot be flooded with junk;
// single Register stays open to everyone.
func RegisterBatch(cur realm, paths string) string {
	if caller(cur) != chartedBy {
		panic("only the chart keeper may batch-chart, caller=" + string(caller(cur)))
	}
	lines := strings.Split(paths, "\n")
	if len(lines) > maxBatch {
		panic("batch too large, max " + strconv.Itoa(maxBatch))
	}
	added, skipped := 0, 0
	for _, p := range lines {
		p = strings.TrimSpace(p)
		if p == "" || !validPath(p) {
			skipped++
			continue
		}
		if _, fresh := register(p, ""); fresh {
			added++
		} else {
			skipped++
		}
	}
	logEvent("Expedition charted " + strconv.Itoa(added) + " new islands")
	return "charted=" + strconv.Itoa(added) + " skipped=" + strconv.Itoa(skipped) +
		" total=" + strconv.Itoa(len(islands))
}

// Heartbeat grows an island. A realm calls this (directly, or through the
// importable atlas package docs) whenever it does something worth
// celebrating; uncharted realms are charted on first heartbeat.
func Heartbeat(cur realm, path string) string {
	if !validPath(path) {
		panic("path must look like gno.land/r/<namespace>/<name>")
	}
	id, _ := register(path, "")
	islands[id].Activity++
	return islands[id].Name + " activity=" + strconv.FormatInt(islands[id].Activity, 10)
}

// PlantFlag leaves your flag on an island. Flags make islands grow and
// show on the island page; one flag per sailor per island is enforced by
// the honour system of the sea (repeat flags still count, at gas cost).
func PlantFlag(cur realm, id int) string {
	isle := islandAt(id)
	isle.Flags++
	totalFlags++
	logEvent("Flag planted on " + isle.Name)
	return isle.Name + " flags=" + strconv.FormatInt(isle.Flags, 10)
}

// Tip sends attached ugnot straight to the island owner's address (the g1
// namespace in its path). The realm never keeps tips.
func Tip(cur realm, id int) string {
	isle := islandAt(id)
	owner := atlasgen.Owner(isle.Path)
	if owner == "" {
		panic("this island has no g1 owner to tip")
	}
	if !cur.Previous().IsUserCall() {
		panic("tips must come from a direct wallet call")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("attach ugnot to tip")
	}
	amount := sent[0].Amount
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), address(owner), chain.NewCoins(chain.NewCoin(denom, amount)))
	isle.Tips += amount
	isle.TipCount++
	totalTips += amount
	logEvent("Tip of " + strconv.FormatInt(amount, 10) + "ugnot landed on " + isle.Name)
	return "tipped " + strconv.FormatInt(amount, 10) + "ugnot to " + isle.Name
}

// Rename lets an island's owner give it a proper name.
func Rename(cur realm, id int, name string) string {
	isle := islandAt(id)
	if string(caller(cur)) != atlasgen.Owner(isle.Path) {
		panic("only the island owner may rename it")
	}
	isle.Name = clean(name, maxNameLen)
	return isle.Name
}

func islandAt(id int) *Island {
	if id < 0 || id >= len(islands) {
		panic("no island with that id")
	}
	return &islands[id]
}

func score(i *Island) int64 {
	return i.Activity*3 + i.Flags*2 + i.TipCount*5 + i.Tips/100000
}

// ---------- views for other realms / queries ----------

func IslandCount() int { return len(islands) }

func IslandInfo(id int) string {
	i := islandAt(id)
	rx, ry := atlasgen.Region(i.Path)
	return "id=" + strconv.Itoa(id) + " name=" + i.Name + " path=" + i.Path +
		" biome=" + atlasgen.Biome(i.Path) +
		" region=" + strconv.FormatInt(rx, 10) + "," + strconv.FormatInt(ry, 10) +
		" activity=" + strconv.FormatInt(i.Activity, 10) +
		" flags=" + strconv.FormatInt(i.Flags, 10) +
		" tips=" + strconv.FormatInt(i.Tips, 10)
}

func Lookup(path string) string {
	if id, ok := index[path]; ok {
		return IslandInfo(id)
	}
	return "uncharted"
}

// ---------- rendering ----------

func esc(s string) string {
	s = strings.ReplaceAll(s, "&", "&amp;")
	s = strings.ReplaceAll(s, "<", "&lt;")
	return strings.ReplaceAll(s, ">", "&gt;")
}

func islandSVG(i *Island, id int, label bool) string {
	x, y := atlasgen.Pos(i.Path)
	rx, ry := atlasgen.Region(i.Path)
	cx, cy := x-rx*atlasgen.RegionW, y-ry*atlasgen.RegionH
	pal := atlasgen.Palette(i.Path)
	act := score(i)
	var b strings.Builder
	b.WriteString("<a href=\":island/" + strconv.Itoa(id) + "\">")
	// shallow-water halo
	b.WriteString("<polygon points=\"" + atlasgen.Coastline(i.Path, cx, cy, act+30) +
		"\" fill=\"#7fd4e8\" opacity=\"0.45\"/>")
	b.WriteString("<polygon points=\"" + atlasgen.Coastline(i.Path, cx, cy, act) +
		"\" fill=\"" + pal[1] + "\" stroke=\"" + pal[0] + "\" stroke-width=\"5\" stroke-linejoin=\"round\"/>")
	b.WriteString("<polygon points=\"" + atlasgen.Coastline(i.Path, cx, cy, act/2) +
		"\" fill=\"" + pal[2] + "\" opacity=\"0.75\"/>")
	for _, peak := range strings.Split(atlasgen.Peaks(i.Path, cx, cy, act), ";") {
		f := strings.Split(peak, ",")
		if len(f) != 3 {
			continue
		}
		px, _ := strconv.ParseInt(f[0], 10, 64)
		py, _ := strconv.ParseInt(f[1], 10, 64)
		pr, _ := strconv.ParseInt(f[2], 10, 64)
		b.WriteString("<polygon points=\"" +
			strconv.FormatInt(px-pr, 10) + "," + strconv.FormatInt(py+pr, 10) + " " +
			strconv.FormatInt(px, 10) + "," + strconv.FormatInt(py-pr, 10) + " " +
			strconv.FormatInt(px+pr, 10) + "," + strconv.FormatInt(py+pr, 10) +
			"\" fill=\"" + pal[3] + "\" opacity=\"0.85\"/>")
	}
	if i.Flags > 0 {
		b.WriteString("<g><line x1=\"" + strconv.FormatInt(cx, 10) + "\" y1=\"" + strconv.FormatInt(cy, 10) +
			"\" x2=\"" + strconv.FormatInt(cx, 10) + "\" y2=\"" + strconv.FormatInt(cy-26, 10) +
			"\" stroke=\"#333\" stroke-width=\"2\"/><polygon points=\"" +
			strconv.FormatInt(cx, 10) + "," + strconv.FormatInt(cy-26, 10) + " " +
			strconv.FormatInt(cx+16, 10) + "," + strconv.FormatInt(cy-20, 10) + " " +
			strconv.FormatInt(cx, 10) + "," + strconv.FormatInt(cy-14, 10) +
			"\" fill=\"#e25822\"><animate attributeName=\"opacity\" values=\"1;0.55;1\" dur=\"2s\" repeatCount=\"indefinite\"/></polygon></g>")
	}
	if label {
		b.WriteString("<text x=\"" + strconv.FormatInt(cx, 10) + "\" y=\"" +
			strconv.FormatInt(cy+atlasgen.Radius(act)+22, 10) +
			"\" text-anchor=\"middle\" font-size=\"19\" font-family=\"Georgia,serif\" fill=\"#0b3556\">" +
			esc(i.Name) + "</text>")
	}
	b.WriteString("</a>")
	return b.String()
}

func seaSVG(inner string, title string) string {
	return "<svg viewBox=\"0 0 1000 1000\" width=\"100%\" xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" aria-label=\"" + esc(title) + "\">" +
		"<defs><linearGradient id=\"sea\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"1\">" +
		"<stop offset=\"0\" stop-color=\"#bfe9f5\"/><stop offset=\"1\" stop-color=\"#4aa3c7\"/></linearGradient></defs>" +
		"<rect width=\"1000\" height=\"1000\" fill=\"url(#sea)\"/>" +
		"<g stroke=\"#ffffff\" stroke-width=\"2\" fill=\"none\" opacity=\"0.5\">" +
		"<path d=\"M60 140 q30 -14 60 0 q30 14 60 0\"><animate attributeName=\"opacity\" values=\"0.5;0.15;0.5\" dur=\"4s\" repeatCount=\"indefinite\"/></path>" +
		"<path d=\"M700 820 q30 -14 60 0 q30 14 60 0\"><animate attributeName=\"opacity\" values=\"0.15;0.5;0.15\" dur=\"5s\" repeatCount=\"indefinite\"/></path>" +
		"<path d=\"M420 480 q24 -11 48 0 q24 11 48 0\"><animate attributeName=\"opacity\" values=\"0.4;0.1;0.4\" dur=\"6s\" repeatCount=\"indefinite\"/></path></g>" +
		"<g fill=\"#ffffff\" opacity=\"0.85\"><ellipse cx=\"180\" cy=\"90\" rx=\"70\" ry=\"20\"/>" +
		"<ellipse cx=\"240\" cy=\"78\" rx=\"46\" ry=\"16\"/>" +
		"<animateTransform attributeName=\"transform\" type=\"translate\" values=\"-40 0; 760 0; -40 0\" dur=\"90s\" repeatCount=\"indefinite\"/></g>" +
		inner +
		"<text x=\"500\" y=\"52\" text-anchor=\"middle\" font-size=\"34\" font-family=\"Georgia,serif\" fill=\"#0b3556\">" + esc(title) + "</text>" +
		"</svg>"
}

func Render(path string) string {
	switch {
	case path == "" || path == "map":
		return renderOcean()
	case strings.HasPrefix(path, "region/"):
		parts := strings.Split(path, "/")
		if len(parts) == 3 {
			rx, e1 := strconv.ParseInt(parts[1], 10, 64)
			ry, e2 := strconv.ParseInt(parts[2], 10, 64)
			if e1 == nil && e2 == nil && rx >= 0 && rx < atlasgen.RegionsX && ry >= 0 && ry < atlasgen.RegionsY {
				return renderRegion(rx, ry)
			}
		}
		return "# Lost at sea\n\nRegions run 0-9 across and 0-5 down. [Back to the ocean](:map)"
	case strings.HasPrefix(path, "island/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "island/"))
		if err == nil && id >= 0 && id < len(islands) {
			return renderIsland(id)
		}
		return "# Uncharted waters\n\nNo island with that id. [Back to the ocean](:map)"
	case path == "leaderboard":
		return renderLeaderboard()
	case strings.HasPrefix(path, "search/"):
		return renderSearch(strings.TrimPrefix(path, "search/"))
	default:
		return renderOcean()
	}
}

func renderOcean() string {
	var b strings.Builder
	b.WriteString("# Realm Atlas\n\n")
	b.WriteString("**" + strconv.Itoa(len(islands)) + " islands charted** — every realm on this chain is an island, " +
		"generated from its path and growing with its activity. Click a sea to sail in.\n\n")
	// ocean grid: one cell per region, shaded by island count
	var inner strings.Builder
	max := int64(1)
	for ry := int64(0); ry < atlasgen.RegionsY; ry++ {
		for rx := int64(0); rx < atlasgen.RegionsX; rx++ {
			if regionCounts[ry][rx] > max {
				max = regionCounts[ry][rx]
			}
		}
	}
	for ry := int64(0); ry < atlasgen.RegionsY; ry++ {
		for rx := int64(0); rx < atlasgen.RegionsX; rx++ {
			n := regionCounts[ry][rx]
			depth := 25 + n*65/max // percent opacity of deep blue
			x, y := rx*100, 160+ry*130
			inner.WriteString("<a href=\":region/" + strconv.FormatInt(rx, 10) + "/" + strconv.FormatInt(ry, 10) + "\">" +
				"<rect x=\"" + strconv.FormatInt(x+4, 10) + "\" y=\"" + strconv.FormatInt(y+4, 10) +
				"\" width=\"92\" height=\"122\" rx=\"14\" fill=\"#0b5e8a\" fill-opacity=\"0." +
				strconv.FormatInt(depth, 10) + "\" stroke=\"#ffffff\" stroke-opacity=\"0.6\"/>" +
				"<text x=\"" + strconv.FormatInt(x+50, 10) + "\" y=\"" + strconv.FormatInt(y+68, 10) +
				"\" text-anchor=\"middle\" font-size=\"30\" font-family=\"Georgia,serif\" fill=\"#ffffff\">" +
				strconv.FormatInt(n, 10) + "</text></a>")
		}
	}
	b.WriteString(seaSVG(inner.String(), "The Realm Atlas Ocean") + "\n\n")
	b.WriteString("[Great islands leaderboard](:leaderboard) · Sail a sea above, or search: `:search/<name>`\n\n")
	b.WriteString("## Latest from the sea\n\n")
	for i := len(events) - 1; i >= 0 && i >= len(events)-12; i-- {
		b.WriteString("- " + events[i] + "\n")
	}
	b.WriteString("\n## Chart your realm\n\nCall `Register` with your realm path, then `Heartbeat` whenever your realm acts — " +
		"your island grows. Import `gno.land/p/g1yfw3upppgepahra50lkyrtthc95t0rvpwutmd5/atlas/v0` " +
		"to generate island coastlines and biomes inside your own realm.\n")
	return b.String()
}

func regionIslands(rx, ry int64) []int {
	var ids []int
	for id := range islands {
		x, y := atlasgen.Region(islands[id].Path)
		if x == rx && y == ry {
			ids = append(ids, id)
		}
	}
	return ids
}

func renderRegion(rx, ry int64) string {
	ids := regionIslands(rx, ry)
	var inner strings.Builder
	// label only the 14 largest islands to keep the chart readable
	labelled := map[int]bool{}
	for n := 0; n < 14 && n < len(ids); n++ {
		best, bestScore := -1, int64(-1)
		for _, id := range ids {
			if !labelled[id] && score(&islands[id]) >= bestScore {
				best, bestScore = id, score(&islands[id])
			}
		}
		if best >= 0 {
			labelled[best] = true
		}
	}
	for _, id := range ids {
		inner.WriteString(islandSVG(&islands[id], id, labelled[id]))
	}
	title := "Sea " + strconv.FormatInt(rx, 10) + "," + strconv.FormatInt(ry, 10) +
		" — " + strconv.Itoa(len(ids)) + " islands"
	var b strings.Builder
	b.WriteString("# " + title + "\n\n[Back to the ocean](:map)\n\n")
	b.WriteString(seaSVG(inner.String(), title) + "\n\n")
	// harbour list, largest first, capped
	shown := 0
	used := map[int]bool{}
	for shown < 40 && shown < len(ids) {
		best, bestScore := -1, int64(-1)
		for _, id := range ids {
			if !used[id] && score(&islands[id]) >= bestScore {
				best, bestScore = id, score(&islands[id])
			}
		}
		if best < 0 {
			break
		}
		used[best] = true
		i := &islands[best]
		b.WriteString("- [" + i.Name + "](:island/" + strconv.Itoa(best) + ") — " +
			atlasgen.Biome(i.Path) + ", `" + i.Path + "`\n")
		shown++
	}
	if len(ids) > shown {
		b.WriteString("\n…and " + strconv.Itoa(len(ids)-shown) + " smaller islands on the chart above.\n")
	}
	return b.String()
}

func renderIsland(id int) string {
	i := &islands[id]
	rx, ry := atlasgen.Region(i.Path)
	inner := islandSVG(i, id, true)
	// neighbours in the same sea, small
	neighbours := 0
	for _, nid := range regionIslands(rx, ry) {
		if nid != id && neighbours < 18 {
			inner += islandSVG(&islands[nid], nid, false)
			neighbours++
		}
	}
	var b strings.Builder
	b.WriteString("# " + i.Name + "\n\n")
	b.WriteString(seaSVG(inner, i.Name) + "\n\n")
	b.WriteString("- **Realm:** [`" + i.Path + "`](/r/" + strings.TrimPrefix(i.Path, realmPrefix) + ")\n")
	b.WriteString("- **Biome:** " + atlasgen.Biome(i.Path) + "\n")
	b.WriteString("- **Sea:** [" + strconv.FormatInt(rx, 10) + "," + strconv.FormatInt(ry, 10) +
		"](:region/" + strconv.FormatInt(rx, 10) + "/" + strconv.FormatInt(ry, 10) + ")\n")
	b.WriteString("- **Activity:** " + strconv.FormatInt(i.Activity, 10) + " heartbeats · " +
		strconv.FormatInt(i.Flags, 10) + " flags · " +
		strconv.FormatInt(i.TipCount, 10) + " tips (" + strconv.FormatInt(i.Tips, 10) + "ugnot)\n")
	b.WriteString("\nPlant a flag with `PlantFlag(" + strconv.Itoa(id) + ")`, tip the owner with `Tip(" +
		strconv.Itoa(id) + ")` plus attached ugnot. [Back to the ocean](:map)\n")
	return b.String()
}

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Great Islands\n\n[Back to the ocean](:map)\n\n")
	b.WriteString("Ranked by heartbeats, flags and tips. " + strconv.Itoa(len(islands)) +
		" islands charted, " + strconv.FormatInt(totalFlags, 10) + " flags planted, " +
		strconv.FormatInt(totalTips, 10) + "ugnot tipped.\n\n")
	used := map[int]bool{}
	for rank := 1; rank <= 25 && rank <= len(islands); rank++ {
		best, bestScore := -1, int64(-1)
		for id := range islands {
			if !used[id] && score(&islands[id]) > bestScore {
				best, bestScore = id, score(&islands[id])
			}
		}
		if best < 0 {
			break
		}
		used[best] = true
		i := &islands[best]
		b.WriteString(strconv.Itoa(rank) + ". [" + i.Name + "](:island/" + strconv.Itoa(best) + ") — " +
			atlasgen.Biome(i.Path) + " · score " + strconv.FormatInt(bestScore, 10) +
			" · `" + i.Path + "`\n")
	}
	return b.String()
}

func renderSearch(term string) string {
	term = strings.ToLower(clean(term, 40))
	var b strings.Builder
	b.WriteString("# Charting a course to \"" + term + "\"\n\n[Back to the ocean](:map)\n\n")
	found := 0
	for id := range islands {
		i := &islands[id]
		if strings.Contains(strings.ToLower(i.Path), term) || strings.Contains(strings.ToLower(i.Name), term) {
			b.WriteString("- [" + i.Name + "](:island/" + strconv.Itoa(id) + ") — `" + i.Path + "`\n")
			found++
			if found >= 50 {
				break
			}
		}
	}
	if found == 0 {
		b.WriteString("No island matches. Chart it yourself with `Register`.\n")
	}
	return b.String()
}
