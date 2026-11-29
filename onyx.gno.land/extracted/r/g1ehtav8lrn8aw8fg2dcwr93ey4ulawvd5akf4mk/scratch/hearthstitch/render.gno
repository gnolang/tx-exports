package hearthstitch

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const archivePageSize = 6

// Render is the whole user interface. Paths:
//
//	""                 the live cloth, the stitch form, stats and the top 5
//	"board"            leaderboard
//	"stats"            colour statistics
//	"palette"          the 16 colours and their indexes
//	"archive[/N]"      daily snapshots, newest first, page N
//	"day/YYYY-MM-DD"   one archived day
//	"stitcher/g1..."   one contributor
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "board":
		return renderBoard()
	case path == "stats":
		return renderStats()
	case path == "palette":
		return renderPalette()
	case path == "archive":
		return renderArchive(1)
	case strings.HasPrefix(path, "archive/"):
		n, err := strconv.Atoi(path[len("archive/"):])
		if err != nil || n < 1 {
			return notFound(path)
		}
		return renderArchive(n)
	case strings.HasPrefix(path, "day/"):
		return renderDay(path[len("day/"):])
	case strings.HasPrefix(path, "stitcher/"):
		return renderStitcher(path[len("stitcher/"):])
	}
	return notFound(path)
}

// pkgPath is captured once, at deployment, when the current realm is
// guaranteed to be this package.
var pkgPath string

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
}

func base() string {
	if pkgPath == "" {
		pkgPath = unsafe.CurrentRealm().PkgPath()
	}
	return strings.TrimPrefix(pkgPath, "gno.land")
}

func link(label, path string) string {
	if path == "" {
		return "[" + label + "](" + base() + ")"
	}
	return "[" + label + "](" + base() + ":" + path + ")"
}

func nav() string {
	return link("Cloth", "") + " · " + link("Leaderboard", "board") + " · " + link("Stats", "stats") +
		" · " + link("Palette", "palette") + " · " + link("Daily archive", "archive") + "\n\n"
}

func notFound(path string) string {
	return "# Hearthstitch\n\n" + nav() + "Nothing is stitched at `" + sanitize(path) + "`.\n"
}

// sanitize keeps user-supplied path fragments from injecting markdown.
func sanitize(s string) string {
	var b strings.Builder
	for i := 0; i < len(s) && i < 64; i++ {
		c := s[i]
		if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '/' || c == '_' {
			b.WriteByte(c)
		}
	}
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func who(a address) string {
	return link(short(a), "stitcher/"+a.String())
}

func stamp(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04") + " UTC"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Hearthstitch\n\n")
	b.WriteString("One shared 32×32 cloth, stitched one cell at a time by everyone at the fire. ")
	b.WriteString("Every cell, every counter and every daily snapshot on this page is realm state.\n\n")
	b.WriteString(nav())
	b.WriteString(img("The live cloth", clothSVG(rows, 544, lastX, lastY)))
	b.WriteString("\n\n")

	if total == 0 {
		b.WriteString("_The cloth is empty. Place the first stitch._\n\n")
	} else {
		b.WriteString("Latest stitch: **" + paletteNames[lastColor] + "** at (" + strconv.Itoa(lastX) + ", " +
			strconv.Itoa(lastY) + ") by " + who(lastBy) + " — outlined in white.\n\n")
	}

	b.WriteString("## Place a stitch\n\n")
	b.WriteString("Pick a cell with the rulers (x → right, y ↓ down, both 0–31) and a colour. ")
	b.WriteString("One stitch per wallet every " + strconv.Itoa(CooldownSeconds) + " seconds.\n\n")
	b.WriteString("<gno-form exec=\"Place\">\n")
	b.WriteString("<gno-input name=\"x\" type=\"number\" placeholder=\"x: 0 to 31\" required=\"true\" />\n")
	b.WriteString("<gno-input name=\"y\" type=\"number\" placeholder=\"y: 0 to 31\" required=\"true\" />\n")
	for i := 0; i < PaletteSize; i++ {
		b.WriteString("<gno-select name=\"color\" value=\"" + strconv.Itoa(i) + "\" description=\"" +
			strconv.Itoa(i) + " " + paletteNames[i] + "\" />\n")
	}
	b.WriteString("</gno-form>\n\n")
	b.WriteString("Colour chart: " + link("palette", "palette") + ". Prefer a terminal? `gnokey maketx call -pkgpath " +
		pkgPath + " -func Place -args X -args Y -args COLOR …`\n\n")

	b.WriteString("## The fire so far\n\n")
	b.WriteString("| Stitches | Hands | Today | Reworked cells | Snapshots |\n|---|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(total) + " | " + strconv.Itoa(stitchers.Size()) + " | " +
		strconv.Itoa(liveDayCount()) + " | " + strconv.Itoa(overwrites) + " | " + strconv.Itoa(snapshots.Size()) + " |\n\n")
	if c, n := TopColor(); c >= 0 {
		b.WriteString("Most used colour: " + img(paletteNames[c], swatchSVG(c)) + " **" + paletteNames[c] +
			"** (" + strconv.Itoa(n) + " stitches). " + link("All colour stats", "stats") + "\n\n")
	}

	b.WriteString("## Top hands\n\n")
	b.WriteString(boardTable(5))
	b.WriteString("\n" + link("Full leaderboard", "board") + " · " + link("Daily archive", "archive") + "\n")
	return b.String()
}

// liveDayCount is today's stitch count even if no rollover has happened yet.
func liveDayCount() int {
	if today() != curDay {
		return 0
	}
	return dayCount
}

func boardTable(n int) string {
	if len(top) == 0 {
		return "_Nobody yet. The first stitch takes the first seat._\n"
	}
	var b strings.Builder
	b.WriteString("| # | Hand | Stitches | Streak | Favourite |\n|---|---|---|---|---|\n")
	for i, a := range top {
		if i >= n {
			break
		}
		s := stitchers.Get(a.String()).(*Stitcher)
		f := favOf(s)
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + who(a) + " | " + strconv.Itoa(s.Count) + " | " +
			strconv.Itoa(s.Streak) + " d | " + img(paletteNames[f], swatchSVG(f)) + " " + paletteNames[f] + " |\n")
	}
	return b.String()
}

func favOf(s *Stitcher) int {
	best := 0
	for i, c := range s.Fav {
		if c > s.Fav[best] {
			best = i
		}
	}
	return best
}

func renderBoard() string {
	return "# Hearthstitch · Leaderboard\n\n" + nav() +
		"The " + strconv.Itoa(TopSize) + " hands with the most stitches of all time. " +
		"Streak counts consecutive UTC days with at least one stitch.\n\n" + boardTable(TopSize)
}

func renderStats() string {
	var b strings.Builder
	b.WriteString("# Hearthstitch · Stats\n\n" + nav())
	b.WriteString("**" + strconv.Itoa(total) + "** stitches by **" + strconv.Itoa(stitchers.Size()) +
		"** hands; **" + strconv.Itoa(overwrites) + "** of them reworked a cell someone had already coloured.\n\n")
	b.WriteString("## Stitches placed per colour (all time)\n\n")
	b.WriteString(img("Stitches per colour", barSVG(colorUsed)) + "\n\n")
	b.WriteString("## Cells showing each colour right now\n\n")
	b.WriteString(img("Cells per colour", barSVG(census(rows))) + "\n")
	return b.String()
}

func renderPalette() string {
	var b strings.Builder
	b.WriteString("# Hearthstitch · Palette\n\n" + nav())
	b.WriteString("Sixteen colours, so a cell costs four bits. Use the index as the `color` argument.\n\n")
	b.WriteString("| Index | Colour | Name | Hex |\n|---|---|---|---|\n")
	for i := 0; i < PaletteSize; i++ {
		b.WriteString("| " + strconv.Itoa(i) + " | " + img(paletteNames[i], swatchSVG(i)) + " | " +
			paletteNames[i] + " | `" + palette[i] + "` |\n")
	}
	return b.String()
}

func renderArchive(page int) string {
	var b strings.Builder
	b.WriteString("# Hearthstitch · Daily archive\n\n" + nav())
	n := snapshots.Size()
	if n == 0 {
		b.WriteString("_No day has closed yet. The first snapshot is cut at the first stitch (or `Checkpoint`) after 00:00 UTC._\n")
		return b.String()
	}
	pages := (n + archivePageSize - 1) / archivePageSize
	if page > pages {
		return notFound("archive/" + strconv.Itoa(page))
	}
	b.WriteString("Each UTC day in which somebody stitched is frozen here forever, newest first. Page " +
		strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ".\n\n")
	b.WriteString("| Day | Cloth | Stitches | Hands | All-time |\n|---|---|---|---|---|\n")
	skip := (page - 1) * archivePageSize
	i := 0
	snapshots.ReverseIterate("", "", func(_ string, v any) bool {
		if i >= skip+archivePageSize {
			return true
		}
		if i >= skip {
			s := v.(*Snapshot)
			d := dayLabel(s.Day)
			b.WriteString("| " + link(d, "day/"+d) + " | " + img("Cloth on "+d, clothSVG(unpack(s.Cells), 136, -1, -1)) +
				" | " + strconv.Itoa(s.Stitches) + " | " + strconv.Itoa(s.Hands) + " | " + strconv.Itoa(s.Total) + " |\n")
		}
		i++
		return false
	})
	b.WriteString("\n")
	if page > 1 {
		b.WriteString(link("← Newer", "archive/"+strconv.Itoa(page-1)) + " ")
	}
	if page < pages {
		b.WriteString(link("Older →", "archive/"+strconv.Itoa(page+1)))
	}
	b.WriteString("\n")
	return b.String()
}

func renderDay(day string) string {
	d, ok := parseDay(day)
	if !ok {
		return notFound("day/" + day)
	}
	v := snapshots.Get(dayKey(d))
	if v == nil {
		return "# Hearthstitch · " + dayLabel(d) + "\n\n" + nav() +
			"No snapshot for this day: nobody stitched, or the day has not closed yet.\n"
	}
	s := v.(*Snapshot)
	var b strings.Builder
	b.WriteString("# Hearthstitch · " + dayLabel(d) + "\n\n" + nav())
	b.WriteString("The cloth as it stood when " + dayLabel(d) + " (UTC) ended.\n\n")
	b.WriteString(img("Cloth on "+dayLabel(d), clothSVG(unpack(s.Cells), 544, -1, -1)) + "\n\n")
	b.WriteString("| Stitches that day | Hands that day | All-time stitches at the cut |\n|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(s.Stitches) + " | " + strconv.Itoa(s.Hands) + " | " + strconv.Itoa(s.Total) + " |\n\n")
	if p, ok := neighbour(snapshots, d, false); ok {
		b.WriteString(link("← "+dayLabel(p), "day/"+dayLabel(p)) + " ")
	}
	if nx, ok := neighbour(snapshots, d, true); ok {
		b.WriteString(link(dayLabel(nx)+" →", "day/"+dayLabel(nx)))
	}
	b.WriteString("\n")
	return b.String()
}

// neighbour finds the archived day right after (next) or before d.
func neighbour(t *avl.Tree, d int64, next bool) (int64, bool) {
	var found int64
	ok := false
	pick := func(_ string, v any) bool {
		day := v.(*Snapshot).Day
		if day == d {
			return false // range ends may be inclusive; never return d itself
		}
		found, ok = day, true
		return true
	}
	if next {
		t.Iterate(dayKey(d), "", pick)
	} else {
		t.ReverseIterate("", dayKey(d), pick)
	}
	return found, ok
}

func renderStitcher(a string) string {
	v := stitchers.Get(a)
	if v == nil {
		return "# Hearthstitch · Stitcher\n\n" + nav() + "`" + sanitize(a) + "` has not placed a stitch yet.\n"
	}
	s := v.(*Stitcher)
	var b strings.Builder
	b.WriteString("# Hearthstitch · " + short(s.Addr) + "\n\n" + nav())
	b.WriteString("`" + s.Addr.String() + "`\n\n")
	b.WriteString("| Stitches | Streak | First stitch | Latest stitch | Needle |\n|---|---|---|---|---|\n")
	needle := "ready"
	if w := CooldownLeft(s.Addr); w > 0 {
		needle = "cooling, " + strconv.FormatInt(w, 10) + "s"
	}
	b.WriteString("| " + strconv.Itoa(s.Count) + " | " + strconv.Itoa(s.Streak) + " d | " + stamp(s.First) +
		" | " + stamp(s.Last) + " | " + needle + " |\n\n")
	b.WriteString("## Colours used\n\n" + img("Colours used", barSVG(s.Fav)) + "\n")
	return b.String()
}
