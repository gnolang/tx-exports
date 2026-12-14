package flickerloop2

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/nt/avl/pager/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	galleryPageSize = 4
	stripLineWidth  = 96 // max characters per filmstrip line
)

var (
	router   = mux.NewRouter()
	selfPath string // e.g. gno.land/r/g1.../flickerloop, set in init
)

func initRouter() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("anim/{id}", renderLoop)
	router.HandleFunc("anim/{id}/strip", renderStrip)
	router.HandleFunc("anim/{id}/frame/{n}", renderOneFrame)
	router.HandleFunc("jams", renderJams)
	router.HandleFunc("top", renderTop)
	router.HandleFunc("help", renderHelp)
	router.SetNotFoundHandler(func(res *mux.ResponseWriter, req *mux.Request) {
		res.Write("# Not on the wall\n\nNothing lives at \x60" + md.EscapeText(req.Path) + "\x60. [Back to the gallery](" + link("") + ")\n")
	})
}

// Render serves the gallery pages:
//
//	""                  gallery home, ?page=N for more
//	"anim/{id}"         one loop, playing by block height
//	"anim/{id}/strip"   every frame side by side
//	"anim/{id}/frame/{n}" a single frame
//	"jams"              jams that still have empty slots
//	"top"               most applauded loops
//	"help"              gnokey cheat sheet
func Render(path string) string {
	return router.Render(path)
}

// link builds a gnoweb link to a render path of this realm.
func link(path string) string {
	base := strings.TrimPrefix(selfPath, "gno.land")
	if path == "" {
		return base
	}
	return base + ":" + path
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

func codeBlock(text string) string {
	return "\x60\x60\x60text\n" + text + "\n\x60\x60\x60\n"
}

func plural(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return strconv.Itoa(n) + " " + many
}

func artistLine(l *loop) string {
	cs := l.contributors()
	if len(cs) == 0 {
		return "nobody yet"
	}
	names := make([]string, len(cs))
	for i, a := range cs {
		names[i] = shortAddr(a)
	}
	return strings.Join(names, ", ")
}

func parseID(req *mux.Request) (*loop, bool) {
	id, err := strconv.Atoi(req.GetVar("id"))
	if err != nil {
		return nil, false
	}
	v := loops.Get(idKey(id))
	if v == nil {
		return nil, false
	}
	return v.(*loop), true
}

func notFound(res *mux.ResponseWriter) {
	res.Write("# No such loop\n\n[Back to the gallery](" + link("") + ")\n")
}

// ---- home ----

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString("# Flickerloop\n\n")
	b.WriteString("*A tavern wall of tiny films. Every frame is ASCII, every film lives on-chain, and the wall plays one frame per block: refresh and the picture moves.*\n\n")
	b.WriteString(ufmt.Sprintf("Block %d. %s on the wall, %s open. [Top loops](%s) | [Open jams](%s) | [How to draw](%s)\n\n",
		h, plural(gallery.Size(), "loop", "loops"), plural(openJams.Size(), "jam", "jams"),
		link("top"), link("jams"), link("help")))

	if gallery.Size() == 0 {
		b.WriteString("The wall is bare. Be the first: see [How to draw](" + link("help") + ").\n")
		res.Write(b.String())
		return
	}

	p := pager.NewPager(gallery, galleryPageSize, true) // newest first
	page, err := p.GetPageByPath(req.RawPath)
	if err != nil {
		res.Write("Bad page number.\n")
		return
	}
	for _, item := range page.Items {
		l := item.Value.(*loop)
		b.WriteString(loopCard(l, h))
	}
	if picker := page.Picker(req.Path); picker != "" {
		b.WriteString(picker + "\n")
	}
	res.Write(b.String())
}

func loopCard(l *loop, h int64) string {
	i := l.frameIndexAt(h)
	var b strings.Builder
	b.WriteString("### [" + md.EscapeText(l.title) + "](" + link("anim/"+strconv.Itoa(l.id)) + ")\n\n")
	b.WriteString(codeBlock(l.frames[i]))
	b.WriteString(ufmt.Sprintf("\nFrame %d of %d. %s by %s. %s.\n\n", i+1, len(l.frames), kindLabel(l), artistLine(l), plural(l.applause, "clap", "claps")))
	return b.String()
}

func kindLabel(l *loop) string {
	if l.kind == KindJam {
		return "Jam"
	}
	return "Solo loop"
}

// ---- one loop ----

func renderLoop(res *mux.ResponseWriter, req *mux.Request) {
	l, ok := parseID(req)
	if !ok {
		notFound(res)
		return
	}
	if l.kind == KindJam && !l.published {
		res.Write(renderOpenJam(l))
		return
	}
	if !l.published {
		res.Write(renderDraft(l))
		return
	}
	h := runtime.ChainHeight()
	i := l.frameIndexAt(h)
	id := strconv.Itoa(l.id)
	var b strings.Builder
	b.WriteString("# " + md.EscapeText(l.title) + "\n\n")
	if l.prompt != "" {
		b.WriteString("> " + md.EscapeText(l.prompt) + "\n\n")
	}
	b.WriteString(codeBlock(l.frames[i]))
	b.WriteString(ufmt.Sprintf("\nBlock %d shows frame %d of %d. Refresh for the next one. Intended speed: %d fps.\n\n", h, i+1, len(l.frames), l.fps))
	b.WriteString("[Filmstrip](" + link("anim/"+id+"/strip") + ") | [Back to the wall](" + link("") + ")\n\n")
	b.WriteString("## Credits\n\n")
	b.WriteString(ufmt.Sprintf("- %s, %dx%d, published at block %d\n", kindLabel(l), l.width, l.height, l.publishedAt))
	b.WriteString("- Started by " + l.creator.String() + "\n")
	if l.kind == KindJam {
		for s, a := range l.artists {
			b.WriteString(ufmt.Sprintf("- Slot %d drawn by %s\n", s+1, a.String()))
		}
	}
	b.WriteString("- " + plural(l.applause, "clap", "claps") + "\n")
	if l.minted {
		owner, _ := teller.OwnerOf(tokenID(l.id))
		b.WriteString("- Minted as FLKR #" + id + ", held by " + owner.String() + "\n")
	} else {
		b.WriteString("- Not minted yet\n")
	}
	b.WriteString("\n## Applaud\n\n")
	b.WriteString(codeBlock("gnokey maketx call -pkgpath " + selfPath + " -func Applaud -args " + id + " ..."))
	res.Write(b.String())
}

func renderDraft(l *loop) string {
	return ufmt.Sprintf("# %s\n\nThis loop is still a draft on the easel (%s so far). It will hang on the wall once its creator publishes it.\n\n[Back to the wall](%s)\n",
		md.EscapeText(l.title), plural(len(l.frames), "frame", "frames"), link(""))
}

// renderOpenJam shows a jam in progress. Only the bottom row of each drawn
// frame is shown (the "seam"), like the fold of an exquisite-corpse drawing.
// The frames are public chain data; the fold is a rule of the game, not a
// secret.
func renderOpenJam(l *loop) string {
	id := strconv.Itoa(l.id)
	var b strings.Builder
	b.WriteString("# Jam: " + md.EscapeText(l.title) + "\n\n")
	if l.prompt != "" {
		b.WriteString("> " + md.EscapeText(l.prompt) + "\n\n")
	}
	b.WriteString(ufmt.Sprintf("%d of %d slots drawn, %dx%d characters each. The film stays folded until the last slot is filled; you only see the bottom edge of each drawn frame.\n\n",
		l.filledCount(), len(l.frames), l.width, l.height))
	rule := strings.Repeat("-", l.width)
	var seams strings.Builder
	for s, f := range l.frames {
		num := strconv.Itoa(s + 1)
		if len(num) < 2 {
			num = " " + num
		}
		label := "slot " + num + " "
		if f == "" {
			seams.WriteString(label + "|" + strings.Repeat(".", l.width) + "|  open\n")
			continue
		}
		rows := strings.Split(f, "\n")
		seams.WriteString(label + "|" + rows[len(rows)-1] + "|  " + shortAddr(l.artists[s]) + "\n")
	}
	b.WriteString(codeBlock("        +" + rule + "+\n" + strings.TrimRight(seams.String(), "\n") + "\n        +" + rule + "+"))
	b.WriteString("\n## Draw a slot\n\nOne slot per address. Rows split by \\n, printable ASCII, no backticks.\n\n")
	b.WriteString(codeBlock("gnokey maketx call -pkgpath " + selfPath + " -func DrawSlot -args " + id + " -args <slot-number-minus-1> -args '<frame>' ..."))
	b.WriteString("\n[Back to the wall](" + link("") + ")\n")
	return b.String()
}

// ---- filmstrip ----

func renderStrip(res *mux.ResponseWriter, req *mux.Request) {
	l, ok := parseID(req)
	if !ok || !l.published {
		notFound(res)
		return
	}
	var b strings.Builder
	b.WriteString("# " + md.EscapeText(l.title) + ": filmstrip\n\n")
	b.WriteString(ufmt.Sprintf("%s laid out in order. [Play it](%s)\n\n", plural(len(l.frames), "frame", "frames"), link("anim/"+strconv.Itoa(l.id))))
	b.WriteString(codeBlock(filmstrip(l)))
	res.Write(b.String())
}

// filmstrip lays frames side by side between sprocket rows, wrapping so no
// line is wider than stripLineWidth.
func filmstrip(l *loop) string {
	cell := l.width + 2 // frame plus one space of margin each side
	perRow := (stripLineWidth - 1) / (cell + 1)
	if perRow < 1 {
		perRow = 1
	}
	var out []string
	for start := 0; start < len(l.frames); start += perRow {
		end := start + perRow
		if end > len(l.frames) {
			end = len(l.frames)
		}
		n := end - start
		sprocket := "+"
		labels := " "
		for k := 0; k < n; k++ {
			sprocket += sprocketCell(cell) + "+"
			lbl := ufmt.Sprintf("%d", start+k+1)
			labels += lbl + strings.Repeat(" ", cell-len(lbl)) + " "
		}
		out = append(out, sprocket)
		for r := 0; r < l.height; r++ {
			line := "|"
			for k := start; k < end; k++ {
				rows := strings.Split(l.frames[k], "\n")
				line += " " + rows[r] + " |"
			}
			out = append(out, line)
		}
		out = append(out, sprocket, strings.TrimRight(labels, " "), "")
	}
	return strings.TrimRight(strings.Join(out, "\n"), "\n")
}

func sprocketCell(width int) string {
	s := ""
	for i := 0; i < width; i++ {
		if i%3 == 1 {
			s += "o"
		} else {
			s += "="
		}
	}
	return s
}

func renderOneFrame(res *mux.ResponseWriter, req *mux.Request) {
	l, ok := parseID(req)
	if !ok || !l.published {
		notFound(res)
		return
	}
	n, err := strconv.Atoi(req.GetVar("n"))
	if err != nil || n < 1 || n > len(l.frames) {
		res.Write(ufmt.Sprintf("# No such frame\n\nThis loop has frames 1 to %d.\n", len(l.frames)))
		return
	}
	id := strconv.Itoa(l.id)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s: frame %d of %d\n\n", md.EscapeText(l.title), n, len(l.frames)))
	b.WriteString(codeBlock(l.frames[n-1]))
	b.WriteString("\nDrawn by " + l.artists[n-1].String() + "\n\n")
	prev := n - 1
	if prev < 1 {
		prev = len(l.frames)
	}
	next := n%len(l.frames) + 1
	b.WriteString(ufmt.Sprintf("[Previous](%s) | [Next](%s) | [Play](%s)\n",
		link("anim/"+id+"/frame/"+strconv.Itoa(prev)), link("anim/"+id+"/frame/"+strconv.Itoa(next)), link("anim/"+id)))
	res.Write(b.String())
}

// ---- lists ----

func renderJams(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Open jams\n\nEach jam is one film drawn by many hands, one frame per address.\n\n")
	if openJams.Size() == 0 {
		b.WriteString("No jams are open. Start one with OpenJam; see [How to draw](" + link("help") + ").\n")
		res.Write(b.String())
		return
	}
	openJams.Iterate("", "", func(_ string, v any) bool {
		l := v.(*loop)
		line := ufmt.Sprintf("- [%s](%s): %d of %d slots drawn", md.EscapeText(l.title), link("anim/"+strconv.Itoa(l.id)), l.filledCount(), len(l.frames))
		if l.prompt != "" {
			line += ". Prompt: " + md.EscapeText(l.prompt)
		}
		b.WriteString(line + "\n")
		return false
	})
	res.Write(b.String())
}

func renderTop(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Top loops\n\nThe most applauded films on the wall. One clap per address per loop.\n\n")
	if ranking.Size() == 0 {
		b.WriteString("Nothing has been published yet.\n")
		res.Write(b.String())
		return
	}
	b.WriteString("| Rank | Loop | Claps | Frames | Artists |\n| ---: | --- | ---: | ---: | ---: |\n")
	rank := 0
	ranking.IterateByOffset(0, 10, func(_ string, v any) bool {
		l := v.(*loop)
		rank++
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s) | %d | %d | %d |\n", rank, md.EscapeText(l.title),
			link("anim/"+strconv.Itoa(l.id)), l.applause, len(l.frames), len(l.contributors())))
		return false
	})
	res.Write(b.String())
}

func renderHelp(res *mux.ResponseWriter, req *mux.Request) {
	p := selfPath
	var b strings.Builder
	b.WriteString("# How to draw\n\n")
	b.WriteString(ufmt.Sprintf("Frames are up to %dx%d characters of printable ASCII (no backticks). Split rows with a newline or the two characters \\n. A loop holds %d to %d frames.\n\n", MaxWidth, MaxHeight, MinFrames, MaxFrames))
	b.WriteString("## A solo loop\n\n")
	b.WriteString(codeBlock("gnokey maketx call -pkgpath " + p + " -func CreateLoop -args 'Kettle' -args 12 -args 4 -args 6 ...\n" +
		"gnokey maketx call -pkgpath " + p + " -func AddFrame -args <id> -args ' ( )\\n[___]' ...   (repeat)\n" +
		"gnokey maketx call -pkgpath " + p + " -func Publish -args <id> ..."))
	b.WriteString("\n## A jam\n\n")
	b.WriteString(codeBlock("gnokey maketx call -pkgpath " + p + " -func OpenJam -args 'Title' -args 'Prompt' -args 16 -args 6 -args 4 -args 6 ...\n" +
		"gnokey maketx call -pkgpath " + p + " -func DrawSlot -args <id> -args <slot> -args '<frame>' ..."))
	b.WriteString("\n## Clap and mint\n\n")
	b.WriteString(codeBlock("gnokey maketx call -pkgpath " + p + " -func Applaud -args <id> ...\n" +
		"gnokey maketx call -pkgpath " + p + " -func Mint -args <id> ..."))
	b.WriteString("\n[Back to the wall](" + link("") + ")\n")
	res.Write(b.String())
}
